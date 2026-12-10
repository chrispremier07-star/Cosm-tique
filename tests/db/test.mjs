import EmbeddedPostgres from 'embedded-postgres';
import pg from 'pg';
import fs from 'fs';
import os from 'os';
import path from 'path';

const dir = path.join(os.tmpdir(), 'mc-pg-' + process.pid);
fs.rmSync(dir, { recursive: true, force: true });
const ep = new EmbeddedPostgres({ databaseDir: dir, user: 'postgres', password: 'pw', port: 54329, persistent: false });
await ep.initialise(); await ep.start(); await ep.createDatabase('mc');
const c = new pg.Client({ host: 'localhost', port: 54329, user: 'postgres', password: 'pw', database: 'mc' });
await c.connect();

let pass = 0, fail = 0;
const ok = (cond, msg) => { if (cond) { pass++; console.log('  ✓', msg); } else { fail++; console.log('  ✗', msg); } };

try {
  await c.query(fs.readFileSync(new URL('./stub.sql', import.meta.url), 'utf8'));
  await c.query(fs.readFileSync(new URL('../../supabase/migrations/20261210000000_espace_client.sql', import.meta.url), 'utf8'));
  await c.query('grant all on all tables in schema public to service_role; grant execute on all functions in schema public to service_role;');
  console.log('Migration appliquée');

  // Exécute fn en tant que cliente (ou anonyme si uid null), dans une transaction annulée ou validée.
  const as = async (uid, fn, commit = true) => {
    await c.query('begin');
    try {
      await c.query(`set local role ${uid ? 'authenticated' : 'anon'}`);
      await c.query(`select set_config('request.jwt.claim.sub', $1, true)`, [uid || '']);
      const r = await fn();
      await c.query(commit ? 'commit' : 'rollback');
      return r;
    } catch (e) { await c.query('rollback'); throw e; }
  };
  const fails = async (uid, sql, params, msg) => {
    try { await as(uid, () => c.query(sql, params)); ok(false, msg + ' (aurait dû échouer)'); }
    catch (e) { ok(true, msg + ' → ' + e.message.slice(0, 70)); }
  };
  const q = (uid, sql, params) => as(uid, () => c.query(sql, params));

  const A = (await c.query(`insert into auth.users (email, raw_user_meta_data) values ('awa@ex.ci', '{"full_name":"Awa Koné","phone":"07 48 59 19 94","marketing":true}') returning id`)).rows[0].id;
  const B = (await c.query(`insert into auth.users (email, raw_user_meta_data) values ('bintou@ex.ci', '{"full_name":"<script>x</script>","phone":"123","marketing":false}') returning id`)).rows[0].id;

  console.log('Inscription');
  const pa = (await q(A, 'select * from profiles')).rows;
  ok(pa.length === 1 && pa[0].full_name === 'Awa Koné' && pa[0].phone === '0748591994', 'profil créé, téléphone normalisé, une seule ligne visible');
  const pb = (await q(B, 'select * from profiles')).rows;
  ok(pb[0].phone === null, 'téléphone invalide ignoré à l\'inscription');
  const prefA = (await q(A, 'select * from notification_prefs')).rows[0];
  ok(prefA.promos && prefA.news && prefA.orders && !prefA.ch_push, 'consentement marketing coché : catégories activées, push désactivé');
  const prefB = (await q(B, 'select * from notification_prefs')).rows[0];
  ok(!prefB.promos && !prefB.exclusives && prefB.orders, 'sans consentement : marketing désactivé par défaut');
  ok((await q(A, `select count(*)::int n from consent_log where source='inscription'`)).rows[0].n === 2, 'consentement d\'inscription journalisé');

  console.log('Profils');
  await q(A, `update profiles set commune = 0, landmark = 'Angré 8e tranche' where id = $1`, [A]);
  ok((await q(A, 'select commune from profiles')).rows[0].commune === 0, 'mise à jour de son profil');
  await fails(A, `update profiles set phone = '12345' where id = $1`, [A], 'téléphone invalide refusé');
  const upB = await q(A, `update profiles set full_name = 'Pirate' where id = $1`, [B]);
  ok(upB.rowCount === 0, 'impossible de modifier le profil d\'une autre cliente');
  await fails(A, `update profiles set id = $1 where id = $2`, [B, A], 'impossible de changer d\'identifiant');
  await fails(null, 'select * from profiles', [], 'anonyme : profils inaccessibles');

  console.log('Panier');
  const cart = await q(A, `select save_cart('[{"id":"caramel-lait","qty":2},{"id":"venus-huile","qty":1,"price":1}]'::jsonb) r`);
  ok(JSON.stringify(cart.rows[0].r) === '[{"id":"caramel-lait","qty":2},{"id":"venus-huile","qty":1}]', 'panier enregistré, champs superflus retirés');
  await fails(A, `select save_cart('[{"id":"faux-produit","qty":1}]'::jsonb)`, [], 'produit inexistant refusé');
  await fails(A, `select save_cart('[{"id":"caramel-lait","qty":0}]'::jsonb)`, [], 'quantité nulle refusée');
  await fails(A, `select save_cart('[{"id":"caramel-lait","qty":1.5}]'::jsonb)`, [], 'quantité décimale refusée');
  await fails(A, `select save_cart('[{"id":"caramel-lait","qty":1},{"id":"caramel-lait","qty":1}]'::jsonb)`, [], 'doublon refusé');
  await fails(A, `insert into carts (user_id, items) values ($1, '[]')`, [B], 'écriture directe dans les paniers refusée');
  ok((await q(B, 'select * from carts')).rows.length === 0, 'le panier d\'une autre cliente est invisible');

  console.log('Favoris');
  await q(A, `insert into favorites (user_id, product_id) values ($1, 'banana-oil')`, [A]);
  ok((await q(A, 'select * from favorites')).rows.length === 1, 'favori ajouté');
  await fails(A, `insert into favorites (user_id, product_id) values ($1, 'banana-oil')`, [B], 'impossible d\'ajouter un favori pour une autre cliente');
  ok((await q(B, 'select * from favorites')).rows.length === 0, 'favoris d\'autrui invisibles');

  console.log('Commandes');
  const tomorrow = new Date(Date.now() + 86400000).toISOString().slice(0, 10);
  const place = (uid, items, mode = 'abidjan', zone = 0, date = tomorrow, pay = 'wave', phone = '07 48 59 19 94') =>
    q(uid, `select * from place_order($1::jsonb, $2, $3::smallint, 'Angré 8e tranche', 'Bouaké', null, $4::date, 'Matin', $5, 'Awa Koné', $6, 'awa@ex.ci', 'Merci')`,
      [JSON.stringify(items), mode, zone, date, pay, phone]);
  const o1 = (await place(A, [{ id: 'radiance-coffret', qty: 1, price: 1 }, { id: 'caramel-savon', qty: 3 }])).rows[0];
  ok(o1.subtotal === 35000 + 7500 && o1.shipping === 1500 && o1.total === 44000, 'prix et frais recalculés côté serveur (prix forgé ignoré) : ' + o1.total);
  ok(/^MC\d{6}-[0-9A-F]{5}$/.test(o1.no) && o1.client_phone === '0748591994', 'numéro de commande ' + o1.no + ', téléphone normalisé');
  ok((await q(A, `select items from carts`)).rows[0].items.length === 0, 'panier en ligne vidé après la commande');
  const o2 = (await place(A, [{ id: 'banana-oil', qty: 1 }], 'interieur', null, null, 'om')).rows[0];
  ok(o2.shipping === 3000 && o2.wish_date === null, 'expédition à l\'intérieur : 3 000 FCFA');
  await fails(A, `select place_order('[{"id":"banana-oil","qty":1}]'::jsonb,'interieur',null,'','Bouaké',null,null,null,'cash','Awa','0748591994',null,null)`, [], 'espèces refusées pour une expédition');
  await fails(A, `select place_order('[{"id":"banana-oil","qty":1}]'::jsonb,'abidjan',99::smallint,'Angré','',null,'${tomorrow}'::date,null,'wave','Awa','0748591994',null,null)`, [], 'commune inexistante refusée');
  await fails(A, `select place_order('[{"id":"banana-oil","qty":1}]'::jsonb,'retrait',null,'','',null,'2020-01-01'::date,null,'wave','Awa','0748591994',null,null)`, [], 'date passée refusée');
  await fails(A, `select place_order('[]'::jsonb,'retrait',null,'','',null,'${tomorrow}'::date,null,'wave','Awa','0748591994',null,null)`, [], 'panier vide refusé');
  await fails(A, `select place_order('[{"id":"banana-oil","qty":1}]'::jsonb,'retrait',null,'','',null,'${tomorrow}'::date,null,'wave','A','0748591994',null,null)`, [], 'nom trop court refusé');
  await fails(A, `select place_order('[{"id":"banana-oil","qty":1}]'::jsonb,'retrait',null,'','',null,'${tomorrow}'::date,null,'wave','Awa Koné','0912345678',null,null)`, [], 'numéro non ivoirien refusé');
  await fails(null, `select place_order('[{"id":"banana-oil","qty":1}]'::jsonb,'retrait',null,'','',null,'${tomorrow}'::date,null,'wave','Awa','0748591994',null,null)`, [], 'anonyme : commande en ligne refusée');
  await fails(A, `insert into orders (no,user_id,items,subtotal,shipping,total,mode,pay,client_name,client_phone) values ('X',$1,'[]',0,0,0,'retrait','wave','Awa','0748591994')`, [A], 'insertion directe de commande refusée');
  await fails(A, `update orders set status = 'livree' where id = $1`, [o1.id], 'la cliente ne peut pas changer le statut');
  ok((await q(B, 'select * from orders')).rows.length === 0, 'commandes d\'autrui invisibles');
  ok((await q(B, 'select * from order_events')).rows.length === 0, 'suivi d\'autrui invisible');
  await q(A, 'select mark_order_sent($1)', [o1.no]);
  ok((await q(A, 'select sent_whatsapp from orders where id = $1', [o1.id])).rows[0].sent_whatsapp === true, 'envoi WhatsApp signalé');
  for (let i = 0; i < 3; i++) await place(A, [{ id: 'banana-oil', qty: 1 }]);
  await fails(A, `select place_order('[{"id":"banana-oil","qty":1}]'::jsonb,'retrait',null,'','',null,'${tomorrow}'::date,null,'wave','Awa Koné','0748591994',null,null)`, [], 'limite de 5 commandes en 10 minutes');

  console.log('Notifications');
  const nA = (await q(A, 'select * from notifications order by id')).rows;
  ok(nA.length >= 1 && nA[0].category === 'commande' && nA[0].link === '#suivi-' + o1.no, 'notification de commande créée');
  ok((await q(B, 'select * from notifications')).rows.length === 0, 'notifications d\'autrui invisibles');
  await q(A, 'update notifications set read_at = now() where id = $1', [nA[0].id]);
  ok((await q(A, 'select read_at from notifications where id = $1', [nA[0].id])).rows[0].read_at !== null, 'notification marquée comme lue');
  await fails(A, `update notifications set title = 'Faux' where id = $1`, [nA[0].id], 'titre d\'une notification non modifiable');
  await fails(A, `insert into notifications (user_id, category, title) values ($1, 'promo', 'Spam')`, [A], 'la cliente ne peut pas créer de notification');
  await fails(A, 'select * from outbox', [], 'file d\'envoi inaccessible aux clientes');

  console.log('Préférences et consentement');
  await q(B, `update notification_prefs set promos = true, news = true where user_id = $1`, [B]);
  ok((await q(B, `select count(*)::int n from consent_log where source = 'espace'`)).rows[0].n === 2, 'chaque changement est journalisé');
  await fails(B, `update notification_prefs set unsub_token = gen_random_uuid() where user_id = $1`, [B], 'jeton de désabonnement non modifiable');
  await fails(B, `update notification_prefs set ch_whatsapp = true where user_id = $1`, [B], 'WhatsApp exige un numéro');
  await q(B, `update notification_prefs set ch_whatsapp = true, whatsapp_phone = '0505050505' where user_id = $1`, [B]);
  ok((await q(A, 'update notification_prefs set promos = false where user_id = $1', [B])).rowCount === 0, 'impossible de changer les préférences d\'autrui');
  await fails(B, `delete from consent_log`, [], 'journal des consentements non effaçable');

  console.log('Administration');
  await fails(A, `select admin_broadcast('promo','Soldes','-20 %','#boutique')`, [], 'diffusion refusée sans droits d\'administratrice');
  await fails(A, `select admin_set_order_status($1,'livree',null)`, [o1.id], 'changement de statut refusé sans droits');
  await c.query('insert into admins (user_id) values ($1)', [A]);
  await q(A, `update notification_prefs set ch_push = true where user_id = $1`, [A]);
  await q(A, `insert into push_subscriptions (user_id, endpoint, p256dh, auth) values ($1, 'https://fcm.googleapis.com/fcm/send/abc', repeat('k', 87), repeat('a', 22))`, [A]);
  await q(B, `select register_push('https://fcm.googleapis.com/fcm/send/abc', repeat('k', 87), repeat('a', 22))`);
  ok((await c.query(`select user_id from push_subscriptions where endpoint like '%/abc'`)).rows[0].user_id === B, 'appareil partagé : l\'abonnement passe au compte connecté');
  await q(A, `select register_push('https://fcm.googleapis.com/fcm/send/abc', repeat('k', 87), repeat('a', 22))`);
  await fails(A, `select register_push('http://evil.example/x', repeat('k', 87), repeat('a', 22))`, [], 'adresse d\'abonnement non HTTPS refusée');
  ok((await q(A, `select admin_audience('promo') n`)).rows[0].n === 2, 'audience promo : 2 clientes consentantes');
  ok((await q(A, `select admin_audience('exclusif') n`)).rows[0].n === 1, 'audience offres exclusives : 1 cliente');
  const sent = (await q(A, `select admin_broadcast('promo','Soldes de Noël','-20 % sur Radiance','#gamme-radiance') n`)).rows[0].n;
  ok(sent === 2, 'promotion envoyée aux 2 clientes consentantes');
  const ob = (await c.query(`select channel, user_id from outbox order by id`)).rows;
  ok(ob.some(r => r.channel === 'push' && r.user_id === A) && ob.some(r => r.channel === 'whatsapp' && r.user_id === B), 'file d\'envoi : push pour A, WhatsApp pour B');
  await fails(A, `select admin_broadcast('promo','Soldes','x','javascript:alert(1)')`, [], 'lien non interne refusé');
  const st = (await q(A, `select * from admin_set_order_status($1,'confirmee','Paiement Wave reçu, livraison demain matin')`, [o1.id])).rows[0];
  ok(st.status === 'confirmee', 'statut mis à jour par l\'administratrice');
  ok((await q(A, `select count(*)::int n from order_events where order_id = $1`, [o1.id])).rows[0].n === 2, 'étape ajoutée au suivi');
  ok((await q(A, `select count(*)::int n from notifications where title like '%confirmée'`)).rows[0].n === 1, 'cliente notifiée du changement de statut');
  ok((await q(A, `select count(*)::int n from orders`)).rows[0].n >= 5 && (await q(A, `select count(*)::int n from profiles`)).rows[0].n === 2, 'l\'administratrice voit toutes les commandes et profils');

  console.log('Envois (serveur)');
  await c.query('begin; set local role service_role');
  const jobs = (await c.query('select * from claim_outbox(50)')).rows;
  ok(jobs.length === 3 && jobs.filter(j => j.title === 'Soldes de Noël').length === 2 && jobs.some(j => j.category === 'commande'), 'lot réservé (promo ×2 + suivi de commande) : ' + jobs.map(j => j.channel).join(', '));
  ok((await c.query('select * from claim_outbox(50)')).rows.length === 0, 'un envoi réservé n\'est pas repris en double');
  const wj = jobs.find(j => j.channel === 'whatsapp');
  for (const j of jobs.filter(j => j.channel === 'push')) await c.query(`select finish_outbox($1,'sent')`, [j.id]);
  ok(wj.whatsapp_phone === '0505050505', 'numéro WhatsApp transmis pour l\'envoi');
  await c.query(`select finish_outbox($1,'retry','503')`, [wj.id]);
  const st2 = (await c.query('select status from outbox where id = $1', [wj.id])).rows[0].status;
  ok(st2 === 'pending', 'erreur temporaire : remis en attente');
  ok((await c.query(`select whatsapp_optout('0505050505') n`)).rows[0].n === 1, 'réponse STOP : WhatsApp désactivé');
  ok((await c.query(`select count(*)::int n from consent_log where source = 'whatsapp'`)).rows[0].n === 1, 'désinscription WhatsApp journalisée');
  await c.query('commit');
  await fails(A, 'select * from claim_outbox(5)', [], 'clientes : fonctions serveur interdites');
  await c.query(`update notification_prefs set ch_whatsapp = true where user_id = $1`, [B]);

  console.log('Désabonnement');
  const tokB = (await c.query('select unsub_token from notification_prefs where user_id = $1', [B])).rows[0].unsub_token;
  ok((await q(null, `select unsubscribe($1, 'all') r`, [tokB])).rows[0].r === true, 'désabonnement par lien sans connexion');
  const pB2 = (await c.query('select * from notification_prefs where user_id = $1', [B])).rows[0];
  ok(!pB2.promos && !pB2.news && !pB2.ch_whatsapp && pB2.orders, 'marketing et WhatsApp coupés, suivi de commande conservé');
  ok((await c.query(`select count(*)::int n from consent_log where user_id = $1 and source = 'lien'`, [B])).rows[0].n >= 3, 'désabonnement journalisé (source : lien)');
  ok((await q(null, `select unsubscribe(gen_random_uuid(), 'all') r`)).rows[0].r === false, 'jeton inconnu sans effet');
  await fails(null, 'select * from notification_prefs', [], 'anonyme : préférences inaccessibles');

  console.log('Suppression de compte');
  await q(B, 'select delete_my_account()');
  const left = (await c.query(`select (select count(*) from profiles where id=$1)+(select count(*) from notification_prefs where user_id=$1)+(select count(*) from consent_log where user_id=$1)+(select count(*) from notifications where user_id=$1) n`, [B])).rows[0].n;
  ok(+left === 0, 'toutes les données de la cliente supprimées');
} catch (e) {
  fail++; console.error('ERREUR', e);
} finally {
  await c.end(); await ep.stop();
  console.log(`\n${pass} réussis, ${fail} échoués`);
  process.exit(fail ? 1 : 0);
}
