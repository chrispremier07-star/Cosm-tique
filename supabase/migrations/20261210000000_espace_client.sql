-- =====================================================================
-- Mercy Cares : espace client, commandes et notifications
-- À exécuter une seule fois dans Supabase (SQL Editor ou `supabase db push`).
-- Toutes les tables sont protégées par Row Level Security : chaque cliente
-- ne voit et ne modifie que ses propres données. Les prix et les frais de
-- livraison sont recalculés ici, côté serveur : le navigateur ne peut pas
-- les imposer.
-- =====================================================================


-- ---------------------------------------------------------------------
-- Catalogue de référence (prix officiels)
-- ---------------------------------------------------------------------
create table public.products (
  id         text primary key check (id ~ '^[a-z0-9-]{2,60}$'),
  name       text not null check (length(name) between 2 and 120),
  vol        text not null default '' check (length(vol) <= 80),
  price      integer not null check (price > 0 and price < 10000000),
  active     boolean not null default true
);

insert into public.products (id, name, vol, price) values
 ('radiance-coffret','Gamme complète Radiance','5 soins · édition limitée',35000),
 ('radiance-lait','Lait de corps réparateur Radiance','500 ml',10000),
 ('radiance-pot','Savon de corps réparateur Radiance','Pot de 500 g',9000),
 ('radiance-savon','Savon Radiance','Pain de savon',3500),
 ('radiance-huile-spray','Huile de corps réparatrice Radiance, spray','100 ml',7000),
 ('radiance-huile','Huile de corps réparatrice Radiance','100 ml',7000),
 ('caramel-huile','Huile de corps Caramel+++, teint marron','125 ml',8500),
 ('caramel-huile-soin','Huile de soin Caramel','160 ml',7500),
 ('caramel-lait','Lait de corps Caramel','150 ml',6000),
 ('caramel-pot','Savon de corps Teint uniforme Caramel++','Pot de 500 g',7000),
 ('caramel-savon','Savon de corps Caramel','Pain de 80 g',2500),
 ('banana-oil','Banana Oil, huile de soin corporelle','300 ml · formule renforcée',7500),
 ('venus-huile','Huile Vénus','Huile corporelle · flacon pompe',8000),
 ('botanica-gel','Gel douche Botanica Extra','500 ml',10000),
 ('botanica-lait','Lait médicamenté Botanica Extra','250 ml',10000),
 ('botanica-huile','Huile de soin corporelle Botanica Extra','125 ml',10000),
 ('botanica-serum','Sérum corporel Botanica Extra','125 ml',10000);

-- Zones de livraison : l'indice correspond à la liste du site (0 à 13).
create table public.ship_zones (
  id   smallint primary key check (id between 0 and 99),
  name text not null,
  fee  integer not null check (fee >= 0)
);

insert into public.ship_zones (id, name, fee) values
 (0,'Cocody (Riviera, Palmeraie, Angré, II Plateaux)',1500),(1,'Bingerville',2000),(2,'Plateau',2000),
 (3,'Adjamé',2000),(4,'Marcory',2000),(5,'Treichville',2000),(6,'Koumassi',2500),(7,'Attécoubé',2500),
 (8,'Yopougon',2500),(9,'Abobo',2500),(10,'Port-Bouët',3000),(11,'Anyama',3000),(12,'Songon',3500),
 (13,'Grand-Bassam',4000);

create table public.shop_settings (
  id             boolean primary key default true check (id),
  interior_fee   integer not null default 3000 check (interior_fee >= 0)
);
insert into public.shop_settings default values;

-- ---------------------------------------------------------------------
-- Administratrices de la boutique
-- ---------------------------------------------------------------------
create table public.admins (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.admins where user_id = auth.uid());
$$;

-- ---------------------------------------------------------------------
-- Profils
-- ---------------------------------------------------------------------
create table public.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  full_name   text check (full_name is null or length(btrim(full_name)) between 2 and 80),
  phone       text check (phone is null or phone ~ '^(01|05|07|21|25|27)[0-9]{8}$'),
  commune     smallint references public.ship_zones(id),
  landmark    text check (landmark is null or length(landmark) <= 200),
  city        text check (city is null or length(city) <= 80),
  pref_mode   text check (pref_mode is null or pref_mode in ('abidjan','interieur','retrait')),
  pref_pay    text check (pref_pay is null or pref_pay in ('wave','om','mtn','moov','cash')),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

-- ---------------------------------------------------------------------
-- Préférences de notification et consentement
-- Les communications marketing sont désactivées par défaut (opt-in).
-- ---------------------------------------------------------------------
create table public.notification_prefs (
  user_id         uuid primary key references auth.users(id) on delete cascade,
  promos          boolean not null default false,
  exclusives      boolean not null default false,
  news            boolean not null default false,
  orders          boolean not null default true,
  shop            boolean not null default false,
  ch_inapp        boolean not null default true,
  ch_push         boolean not null default false,
  ch_whatsapp     boolean not null default false,
  whatsapp_phone  text check (whatsapp_phone is null or whatsapp_phone ~ '^(01|05|07|21|25|27)[0-9]{8}$'),
  unsub_token     uuid not null default gen_random_uuid() unique,
  updated_at      timestamptz not null default now(),
  constraint whatsapp_needs_phone check (not ch_whatsapp or whatsapp_phone is not null)
);

-- Journal des consentements : ajout seul, jamais modifié.
create table public.consent_log (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references auth.users(id) on delete cascade,
  field      text not null,
  value      boolean not null,
  source     text not null check (source in ('inscription','espace','lien','whatsapp','admin')),
  created_at timestamptz not null default now()
);

-- Création automatique du profil et des préférences à l'inscription.
-- Les choix de consentement faits dans le formulaire d'inscription arrivent
-- dans raw_user_meta_data et sont journalisés.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  m jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  nm text := nullif(btrim(m->>'full_name'), '');
  ph text := nullif(regexp_replace(coalesce(m->>'phone',''), '\D', '', 'g'), '');
  mk boolean := coalesce((m->>'marketing')::boolean, false);
begin
  if nm is not null and length(nm) not between 2 and 80 then nm := null; end if;
  if ph is not null and ph !~ '^(01|05|07|21|25|27)[0-9]{8}$' then ph := null; end if;
  insert into public.profiles (id, full_name, phone) values (new.id, nm, ph);
  insert into public.notification_prefs (user_id, promos, exclusives, news, shop)
    values (new.id, mk, mk, mk, mk);
  insert into public.consent_log (user_id, field, value, source) values
    (new.id, 'marketing', mk, 'inscription'),
    (new.id, 'orders', true, 'inscription');
  return new;
end $$;

create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- Toute modification des préférences est journalisée.
create or replace function public.log_pref_change() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  src text := coalesce(nullif(current_setting('mc.consent_source', true), ''), 'espace');
  f text;
  o jsonb := to_jsonb(old);
  n jsonb := to_jsonb(new);
begin
  foreach f in array array['promos','exclusives','news','orders','shop','ch_inapp','ch_push','ch_whatsapp'] loop
    if o->f is distinct from n->f then
      insert into public.consent_log (user_id, field, value, source) values (new.user_id, f, (n->>f)::boolean, src);
    end if;
  end loop;
  new.updated_at := now();
  return new;
end $$;

create trigger notification_prefs_log before update on public.notification_prefs
  for each row execute function public.log_pref_change();

-- Une cliente ne peut pas changer son jeton de désabonnement ni son identifiant.
create or replace function public.protect_prefs_columns() returns trigger
language plpgsql as $$
begin
  if new.user_id <> old.user_id or new.unsub_token <> old.unsub_token then
    raise exception 'Modification non autorisée';
  end if;
  return new;
end $$;
create trigger notification_prefs_protect before update on public.notification_prefs
  for each row execute function public.protect_prefs_columns();

create or replace function public.touch_updated_at() returns trigger
language plpgsql as $$ begin new.updated_at := now(); return new; end $$;
create trigger profiles_touch before update on public.profiles
  for each row execute function public.touch_updated_at();

create or replace function public.protect_profile_id() returns trigger
language plpgsql as $$
begin
  if new.id <> old.id then raise exception 'Modification non autorisée'; end if;
  return new;
end $$;
create trigger profiles_protect before update on public.profiles
  for each row execute function public.protect_profile_id();

-- ---------------------------------------------------------------------
-- Panier et favoris
-- ---------------------------------------------------------------------
create table public.carts (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  items      jsonb not null default '[]'::jsonb,
  updated_at timestamptz not null default now()
);

-- Le panier est validé côté serveur : produits existants, quantités 1 à 99.
create or replace function public.validate_cart() returns trigger
language plpgsql set search_path = public as $$
declare it jsonb; ids text[] := '{}';
begin
  if jsonb_typeof(new.items) <> 'array' then raise exception 'Panier invalide'; end if;
  if jsonb_array_length(new.items) > 50 then raise exception 'Panier trop volumineux'; end if;
  for it in select * from jsonb_array_elements(new.items) loop
    if jsonb_typeof(it) <> 'object'
       or jsonb_typeof(it->'id') <> 'string'
       or jsonb_typeof(it->'qty') <> 'number'
       or (it->>'qty')::numeric <> trunc((it->>'qty')::numeric)
       or (it->>'qty')::int not between 1 and 99
       or not exists (select 1 from products p where p.id = it->>'id' and p.active)
       or (it->>'id') = any(ids) then
      raise exception 'Article de panier invalide';
    end if;
    ids := ids || (it->>'id');
  end loop;
  new.items := (select coalesce(jsonb_agg(jsonb_build_object('id', e->>'id', 'qty', (e->>'qty')::int)), '[]'::jsonb)
                from jsonb_array_elements(new.items) e);
  new.updated_at := now();
  return new;
end $$;
create trigger carts_validate before insert or update on public.carts
  for each row execute function public.validate_cart();

-- Enregistrement du panier de la cliente connectée (validé par le déclencheur ci-dessus).
create or replace function public.save_cart(p_items jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r jsonb;
begin
  if auth.uid() is null then raise exception 'Connexion requise' using errcode = '28000'; end if;
  insert into carts (user_id, items) values (auth.uid(), p_items)
    on conflict (user_id) do update set items = excluded.items
    returning items into r;
  return r;
end $$;

create table public.favorites (
  user_id    uuid not null references auth.users(id) on delete cascade,
  product_id text not null references public.products(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, product_id)
);

-- ---------------------------------------------------------------------
-- Commandes
-- ---------------------------------------------------------------------
create table public.orders (
  id            uuid primary key default gen_random_uuid(),
  no            text not null unique,
  user_id       uuid not null references auth.users(id) on delete cascade,
  status        text not null default 'nouvelle'
                check (status in ('nouvelle','confirmee','preparation','expediee','livree','annulee')),
  items         jsonb not null,
  subtotal      integer not null check (subtotal >= 0),
  shipping      integer not null check (shipping >= 0),
  total         integer not null check (total = subtotal + shipping),
  mode          text not null check (mode in ('abidjan','interieur','retrait')),
  zone_id       smallint references public.ship_zones(id),
  landmark      text check (landmark is null or length(landmark) <= 200),
  city          text check (city is null or length(city) <= 80),
  carrier       text check (carrier is null or length(carrier) <= 80),
  wish_date     date,
  slot          text check (slot is null or length(slot) <= 40),
  pay           text not null check (pay in ('wave','om','mtn','moov','cash')),
  client_name   text not null check (length(client_name) between 2 and 80),
  client_phone  text not null check (client_phone ~ '^(01|05|07|21|25|27)[0-9]{8}$'),
  client_email  text check (client_email is null or (length(client_email) <= 254 and client_email ~ '^[^\s@]+@[^\s@]+\.[^\s@]+$')),
  note          text check (note is null or length(note) <= 1000),
  sent_whatsapp boolean not null default false,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create index orders_user_idx on public.orders (user_id, created_at desc);
create trigger orders_touch before update on public.orders
  for each row execute function public.touch_updated_at();

create table public.order_events (
  id         bigint generated always as identity primary key,
  order_id   uuid not null references public.orders(id) on delete cascade,
  status     text not null,
  note       text check (note is null or length(note) <= 500),
  created_at timestamptz not null default now()
);
create index order_events_order_idx on public.order_events (order_id, created_at);

-- Passer une commande : tout est recalculé et validé ici.
create or replace function public.place_order(
  p_items jsonb, p_mode text, p_zone smallint, p_landmark text, p_city text, p_carrier text,
  p_date date, p_slot text, p_pay text, p_name text, p_phone text, p_email text, p_note text
) returns public.orders
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  it jsonb; pr products%rowtype; q int;
  lines jsonb := '[]'::jsonb; sub int := 0; ship int := 0;
  ph text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g');
  em text := nullif(btrim(coalesce(p_email,'')), '');
  o public.orders; n text; tries int := 0; ids text[] := '{}';
begin
  if uid is null then raise exception 'Connexion requise' using errcode = '28000'; end if;
  if (select count(*) from orders where user_id = uid and created_at > now() - interval '10 minutes') >= 5 then
    raise exception 'Trop de commandes en peu de temps, réessayez dans quelques minutes';
  end if;
  if ph like '00225%' then ph := substr(ph, 6); elsif ph like '225%' and length(ph) = 13 then ph := substr(ph, 4); end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 50 then
    raise exception 'Panier vide ou invalide';
  end if;
  for it in select * from jsonb_array_elements(p_items) loop
    if jsonb_typeof(it->'qty') <> 'number' or (it->>'qty')::numeric <> trunc((it->>'qty')::numeric) then
      raise exception 'Quantité invalide';
    end if;
    q := (it->>'qty')::int;
    if q not between 1 and 99 then raise exception 'Quantité invalide'; end if;
    select * into pr from products where id = it->>'id' and active;
    if not found then raise exception 'Produit indisponible : %', it->>'id'; end if;
    if pr.id = any(ids) then raise exception 'Produit en double'; end if;
    ids := ids || pr.id;
    lines := lines || jsonb_build_object('id', pr.id, 'name', pr.name, 'vol', pr.vol, 'price', pr.price, 'qty', q);
    sub := sub + pr.price * q;
  end loop;

  if p_mode = 'abidjan' then
    select fee into ship from ship_zones where id = p_zone;
    if not found then raise exception 'Commune invalide'; end if;
    if length(btrim(coalesce(p_landmark,''))) < 3 then raise exception 'Point de repère requis'; end if;
  elsif p_mode = 'interieur' then
    select interior_fee into ship from shop_settings;
    if length(btrim(coalesce(p_city,''))) < 2 then raise exception 'Ville requise'; end if;
    if p_pay = 'cash' then raise exception 'Paiement en espèces indisponible pour les expéditions'; end if;
  elsif p_mode = 'retrait' then
    ship := 0;
  else
    raise exception 'Mode de livraison invalide';
  end if;
  if p_mode <> 'interieur' and (p_date is null or p_date < (now() at time zone 'Africa/Abidjan')::date) then
    raise exception 'Date souhaitée invalide';
  end if;

  loop
    n := 'MC' || to_char(now() at time zone 'Africa/Abidjan', 'YYMMDD') || '-' ||
         upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 5));
    exit when not exists (select 1 from orders where no = n);
    tries := tries + 1; if tries > 5 then raise exception 'Réessayez'; end if;
  end loop;

  insert into orders (no, user_id, items, subtotal, shipping, total, mode, zone_id, landmark, city, carrier,
                      wish_date, slot, pay, client_name, client_phone, client_email, note)
  values (n, uid, lines, sub, ship, sub + ship, p_mode,
          case when p_mode = 'abidjan' then p_zone end,
          nullif(btrim(coalesce(p_landmark,'')), ''), nullif(btrim(coalesce(p_city,'')), ''),
          nullif(btrim(coalesce(p_carrier,'')), ''),
          case when p_mode <> 'interieur' then p_date end,
          nullif(btrim(coalesce(p_slot,'')), ''), p_pay, btrim(coalesce(p_name,'')), ph, em,
          nullif(btrim(coalesce(p_note,'')), ''))
  returning * into o;

  insert into order_events (order_id, status, note) values (o.id, 'nouvelle', 'Commande enregistrée');
  insert into notifications (user_id, category, title, body, link)
    values (uid, 'commande', 'Commande ' || o.no || ' enregistrée',
            'Envoyez votre récapitulatif sur WhatsApp : Mercy Cares vous confirmera la commande et le paiement.',
            '#suivi-' || o.no);
  -- Le panier en ligne est vidé.
  update carts set items = '[]'::jsonb where user_id = uid;
  return o;
end $$;

-- La cliente signale qu'elle a envoyé son récapitulatif sur WhatsApp.
create or replace function public.mark_order_sent(p_no text) returns void
language sql security definer set search_path = public as $$
  update orders set sent_whatsapp = true where no = p_no and user_id = auth.uid();
$$;

-- ---------------------------------------------------------------------
-- Notifications
-- ---------------------------------------------------------------------
create table public.notifications (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references auth.users(id) on delete cascade,
  category   text not null check (category in ('promo','exclusif','nouveaute','commande','boutique')),
  title      text not null check (length(title) between 2 and 120),
  body       text not null default '' check (length(body) <= 1000),
  link       text check (link is null or link ~ '^#[A-Za-z0-9-]{0,80}$'),
  created_at timestamptz not null default now(),
  read_at    timestamptz
);
create index notifications_user_idx on public.notifications (user_id, created_at desc);

-- Une cliente ne peut modifier que la date de lecture de ses notifications.
create or replace function public.protect_notification() returns trigger
language plpgsql as $$
begin
  if (new.user_id, new.category, new.title, new.body, coalesce(new.link,''), new.created_at)
     is distinct from (old.user_id, old.category, old.title, old.body, coalesce(old.link,''), old.created_at) then
    raise exception 'Seule la lecture peut être modifiée';
  end if;
  return new;
end $$;
create trigger notifications_protect before update on public.notifications
  for each row execute function public.protect_notification();

-- File d'envoi vers les canaux externes (push, WhatsApp). Réservée au serveur.
create table public.outbox (
  id              bigint generated always as identity primary key,
  notification_id bigint not null references public.notifications(id) on delete cascade,
  user_id         uuid not null references auth.users(id) on delete cascade,
  channel         text not null check (channel in ('push','whatsapp')),
  status          text not null default 'pending' check (status in ('pending','sending','sent','failed','skipped')),
  attempts        smallint not null default 0,
  last_error      text,
  created_at      timestamptz not null default now(),
  sent_at         timestamptz
);
create index outbox_pending_idx on public.outbox (status, created_at) where status = 'pending';

create table public.push_subscriptions (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references auth.users(id) on delete cascade,
  endpoint   text not null unique check (endpoint ~ '^https://' and length(endpoint) <= 1000),
  p256dh     text not null check (length(p256dh) between 20 and 200),
  auth       text not null check (length(auth) between 8 and 100),
  created_at timestamptz not null default now()
);

-- Enregistre l'appareil de la cliente connectée. Si cet appareil était rattaché à un autre compte
-- (appareil partagé), il passe au compte connecté : seul le navigateur connaît l'adresse d'abonnement.
create or replace function public.register_push(p_endpoint text, p_p256dh text, p_auth text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Connexion requise' using errcode = '28000'; end if;
  insert into push_subscriptions (user_id, endpoint, p256dh, auth) values (auth.uid(), p_endpoint, p_p256dh, p_auth)
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth, created_at = now();
end $$;

-- Catégorie de notification -> colonne de préférence.
create or replace function public.pref_allows(p public.notification_prefs, cat text) returns boolean
language sql immutable as $$
  select case cat
    when 'promo' then p.promos when 'exclusif' then p.exclusives when 'nouveaute' then p.news
    when 'commande' then p.orders when 'boutique' then p.shop else false end;
$$;

-- Chaque notification est mise en file pour les canaux que la cliente a acceptés.
create or replace function public.enqueue_notification() returns trigger
language plpgsql security definer set search_path = public as $$
declare p notification_prefs;
begin
  select * into p from notification_prefs where user_id = new.user_id;
  if not found or not pref_allows(p, new.category) then return new; end if;
  if p.ch_push and exists (select 1 from push_subscriptions where user_id = new.user_id) then
    insert into outbox (notification_id, user_id, channel) values (new.id, new.user_id, 'push');
  end if;
  if p.ch_whatsapp and p.whatsapp_phone is not null then
    insert into outbox (notification_id, user_id, channel) values (new.id, new.user_id, 'whatsapp');
  end if;
  return new;
end $$;
create trigger notifications_enqueue after insert on public.notifications
  for each row execute function public.enqueue_notification();

-- Changement de statut d'une commande (administratrices uniquement).
create or replace function public.admin_set_order_status(p_order uuid, p_status text, p_note text)
returns public.orders
language plpgsql security definer set search_path = public as $$
declare o orders; lbl text;
begin
  if not is_admin() then raise exception 'Accès refusé' using errcode = '42501'; end if;
  if p_status not in ('nouvelle','confirmee','preparation','expediee','livree','annulee') then
    raise exception 'Statut invalide';
  end if;
  if p_note is not null and length(p_note) > 500 then raise exception 'Message trop long'; end if;
  update orders set status = p_status where id = p_order returning * into o;
  if not found then raise exception 'Commande introuvable'; end if;
  insert into order_events (order_id, status, note) values (o.id, p_status, nullif(btrim(coalesce(p_note,'')), ''));
  lbl := case p_status when 'confirmee' then 'confirmée' when 'preparation' then 'en préparation'
          when 'expediee' then 'expédiée' when 'livree' then 'livrée' when 'annulee' then 'annulée' else 'mise à jour' end;
  insert into notifications (user_id, category, title, body, link)
    values (o.user_id, 'commande', 'Commande ' || o.no || ' ' || lbl,
            coalesce(nullif(btrim(coalesce(p_note,'')), ''), 'Le suivi de votre commande a été mis à jour.'),
            '#suivi-' || o.no);
  return o;
end $$;

-- Envoi d'une communication à toutes les clientes qui l'ont acceptée.
create or replace function public.admin_broadcast(p_category text, p_title text, p_body text, p_link text)
returns integer
language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  if not is_admin() then raise exception 'Accès refusé' using errcode = '42501'; end if;
  if p_category not in ('promo','exclusif','nouveaute','boutique') then raise exception 'Catégorie invalide'; end if;
  insert into notifications (user_id, category, title, body, link)
  select p.user_id, p_category, btrim(p_title), coalesce(btrim(p_body), ''), nullif(btrim(coalesce(p_link,'')), '')
  from notification_prefs p
  where pref_allows(p, p_category);
  get diagnostics n = row_count;
  return n;
end $$;

-- Nombre de clientes qui recevraient une communication (aperçu avant envoi).
create or replace function public.admin_audience(p_category text) returns integer
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Accès refusé' using errcode = '42501'; end if;
  return (select count(*) from notification_prefs p where pref_allows(p, p_category));
end $$;

-- Désabonnement par lien, sans connexion. scope : 'all' ou une catégorie marketing ou 'whatsapp'.
create or replace function public.unsubscribe(p_token uuid, p_scope text default 'all') returns boolean
language plpgsql security definer set search_path = public as $$
declare uid uuid;
begin
  select user_id into uid from notification_prefs where unsub_token = p_token;
  if not found then return false; end if;
  perform set_config('mc.consent_source', 'lien', true);
  update notification_prefs set
    promos      = case when p_scope in ('all','promo') then false else promos end,
    exclusives  = case when p_scope in ('all','exclusif') then false else exclusives end,
    news        = case when p_scope in ('all','nouveaute') then false else news end,
    shop        = case when p_scope in ('all','boutique') then false else shop end,
    ch_whatsapp = case when p_scope in ('all','whatsapp') then false else ch_whatsapp end
  where user_id = uid;
  return true;
end $$;

-- Suppression du compte par la cliente (droit à l'effacement).
create or replace function public.delete_my_account() returns void
language plpgsql security definer set search_path = public, auth as $$
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  delete from auth.users where id = auth.uid();
end $$;

-- ---------------------------------------------------------------------
-- Fonctions réservées au serveur (clé service_role, Edge Functions)
-- ---------------------------------------------------------------------
-- Réserve un lot d'envois en attente, sans conflit entre deux exécutions simultanées.
create or replace function public.claim_outbox(p_limit integer default 50)
returns table (id bigint, channel text, user_id uuid, attempts smallint, category text, title text, body text, link text,
               whatsapp_phone text, unsub_token uuid)
language plpgsql security definer set search_path = public as $$
begin
  return query
  with picked as (
    select o.id from outbox o
    where o.status = 'pending' or (o.status = 'sending' and o.created_at < now() - interval '15 minutes' and o.attempts < 5)
    order by o.id limit greatest(1, least(p_limit, 200))
    for update skip locked
  ), upd as (
    update outbox o set status = 'sending', attempts = o.attempts + 1
    from picked where o.id = picked.id
    returning o.*
  )
  select u.id, u.channel, u.user_id, u.attempts, n.category, n.title, n.body, n.link, p.whatsapp_phone, p.unsub_token
  from upd u join notifications n on n.id = u.notification_id
  left join notification_prefs p on p.user_id = u.user_id;
end $$;

-- Clôt un envoi : réussi, abandonné, ou remis en attente pour un nouvel essai.
create or replace function public.finish_outbox(p_id bigint, p_status text, p_error text default null) returns void
language sql security definer set search_path = public as $$
  update outbox set
    status = case when p_status = 'retry' then (case when attempts >= 5 then 'failed' else 'pending' end) else p_status end,
    last_error = left(p_error, 500),
    sent_at = case when p_status = 'sent' then now() else sent_at end
  where id = p_id and p_status in ('sent','failed','skipped','retry');
$$;

-- Désinscription WhatsApp lorsque la cliente répond STOP.
create or replace function public.whatsapp_optout(p_phone text) returns integer
language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  perform set_config('mc.consent_source', 'whatsapp', true);
  update notification_prefs set ch_whatsapp = false where whatsapp_phone = p_phone and ch_whatsapp;
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------------------------------------------------------------------
-- Row Level Security
-- ---------------------------------------------------------------------
alter table public.products           enable row level security;
alter table public.ship_zones         enable row level security;
alter table public.shop_settings      enable row level security;
alter table public.admins             enable row level security;
alter table public.profiles           enable row level security;
alter table public.notification_prefs enable row level security;
alter table public.consent_log        enable row level security;
alter table public.carts              enable row level security;
alter table public.favorites          enable row level security;
alter table public.orders             enable row level security;
alter table public.order_events       enable row level security;
alter table public.notifications      enable row level security;
alter table public.outbox             enable row level security;
alter table public.push_subscriptions enable row level security;

create policy "catalogue lisible" on public.products for select using (true);
create policy "zones lisibles"    on public.ship_zones for select using (true);
create policy "réglages lisibles" on public.shop_settings for select using (true);

create policy "admin se voit" on public.admins for select using (user_id = auth.uid());

create policy "profil : lecture"       on public.profiles for select using (id = auth.uid() or public.is_admin());
create policy "profil : mise à jour"   on public.profiles for update using (id = auth.uid()) with check (id = auth.uid());

create policy "préférences : lecture"      on public.notification_prefs for select using (user_id = auth.uid());
create policy "préférences : mise à jour"  on public.notification_prefs for update using (user_id = auth.uid()) with check (user_id = auth.uid());

create policy "consentements : lecture" on public.consent_log for select using (user_id = auth.uid());

create policy "panier : lecture"  on public.carts for select using (user_id = auth.uid());

create policy "favoris : lecture"     on public.favorites for select using (user_id = auth.uid());
create policy "favoris : ajout"       on public.favorites for insert with check (user_id = auth.uid());
create policy "favoris : suppression" on public.favorites for delete using (user_id = auth.uid());

create policy "commandes : lecture" on public.orders for select using (user_id = auth.uid() or public.is_admin());
create policy "suivi : lecture" on public.order_events for select
  using (exists (select 1 from public.orders o where o.id = order_id and (o.user_id = auth.uid() or public.is_admin())));

create policy "notifications : lecture" on public.notifications for select using (user_id = auth.uid());
create policy "notifications : lecture marquée" on public.notifications for update
  using (user_id = auth.uid()) with check (user_id = auth.uid());

create policy "push : lecture"     on public.push_subscriptions for select using (user_id = auth.uid());
create policy "push : ajout"       on public.push_subscriptions for insert with check (user_id = auth.uid());
create policy "push : suppression" on public.push_subscriptions for delete using (user_id = auth.uid());
-- outbox : aucune politique, donc inaccessible aux clientes (le serveur utilise la clé service_role).

-- Droits : rien n'est accordé au rôle anonyme en dehors du catalogue et du désabonnement.
revoke all on all tables in schema public from anon, authenticated;
revoke execute on all functions in schema public from public, anon, authenticated;

grant select on public.products, public.ship_zones, public.shop_settings to anon, authenticated;
grant select on public.admins to authenticated;
grant select, update (full_name, phone, commune, landmark, city, pref_mode, pref_pay) on public.profiles to authenticated;
grant select, update (promos, exclusives, news, orders, shop, ch_inapp, ch_push, ch_whatsapp, whatsapp_phone)
  on public.notification_prefs to authenticated;
grant select on public.consent_log to authenticated;
grant select on public.carts to authenticated;
grant select, insert, delete on public.favorites to authenticated;
grant select on public.orders, public.order_events to authenticated;
grant select, update (read_at) on public.notifications to authenticated;
grant select, insert, delete on public.push_subscriptions to authenticated;

grant execute on function public.is_admin() to authenticated;
grant execute on function public.place_order(jsonb, text, smallint, text, text, text, date, text, text, text, text, text, text) to authenticated;
grant execute on function public.mark_order_sent(text) to authenticated;
grant execute on function public.save_cart(jsonb) to authenticated;
grant execute on function public.register_push(text, text, text) to authenticated;
grant execute on function public.admin_set_order_status(uuid, text, text) to authenticated;
grant execute on function public.admin_broadcast(text, text, text, text) to authenticated;
grant execute on function public.admin_audience(text) to authenticated;
grant execute on function public.delete_my_account() to authenticated;
grant execute on function public.unsubscribe(uuid, text) to anon, authenticated;
grant execute on function public.pref_allows(public.notification_prefs, text) to authenticated;
grant execute on function public.claim_outbox(integer) to service_role;
grant execute on function public.finish_outbox(bigint, text, text) to service_role;
grant execute on function public.whatsapp_optout(text) to service_role;
grant select, update, delete on public.push_subscriptions to service_role;

-- Temps réel : la cliente reçoit ses nouvelles notifications instantanément.
do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.notifications;
  end if;
end $$;
