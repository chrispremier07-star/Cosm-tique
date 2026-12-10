# Mercy Cares — Boutique en ligne

Site e-commerce de la maison de beauté Mercy Cares (Riviera Palmeraie, Abidjan) : catalogue, recherche, fiches produits, panier, commande avec livraison à Abidjan et paiement Mobile Money, envoi de la commande sur WhatsApp, diagnostic beauté, **espace client sécurisé** et **notifications personnalisées**.

## Structure
- `index.html` : le site complet (HTML, CSS et JavaScript, sans étape de build).
- `img/` : photos des produits (WebP) et icônes de l'application.
- `config.js` : configuration publique (adresse Supabase, clé publique, clé VAPID publique).
- `sw.js`, `manifest.webmanifest` : notifications du navigateur et installation sur l'écran d'accueil.
- `vendor/supabase.js` : bibliothèque cliente Supabase 2.47.10, hébergée avec le site.
- `supabase/migrations/` : base de données (tables, règles d'accès, fonctions).
- `supabase/functions/` : fonctions serveur (`dispatch` pour l'envoi push et WhatsApp, `whatsapp-webhook` pour la réponse STOP).
- `tests/db/` : tests de sécurité de la base sur un Postgres local.

## Fonctionnement
- **Sans compte**, rien ne change : panier, favoris et commandes restent dans le navigateur et la commande part sur WhatsApp.
- **Avec un compte** (e-mail et mot de passe) :
  - panier, favoris, commandes, informations personnelles et préférences sont enregistrés en base et retrouvés sur tous les appareils ;
  - en se connectant, le panier et les favoris de l'appareil sont fusionnés dans le compte.
- **Commandes en ligne** : prix et frais de livraison sont recalculés par le serveur (fonction `place_order`) ; le navigateur ne peut pas les imposer. La cliente envoie toujours son récapitulatif sur WhatsApp, et la boutique fait avancer le statut depuis l'onglet Administration.
- **Notifications** : suivi de commande, promotions, offres exclusives, nouveautés, communications de la boutique.
  - Canaux : centre de notifications du site (en temps réel), notifications du navigateur, WhatsApp.
  - Communications marketing désactivées par défaut, activées seulement avec le consentement de la cliente.
  - Chaque choix est journalisé ; désabonnement possible depuis l'espace, par lien personnel ou en répondant STOP sur WhatsApp.
- **Sécurité** :
  - mots de passe hachés (bcrypt) et sessions à jetons renouvelés, gérés par Supabase Auth ;
  - Row Level Security sur toutes les tables, validation côté serveur par contraintes et fonctions ;
  - limitation à 5 commandes par 10 minutes ;
  - fonctions serveur protégées par secret partagé ou signature Meta ;
  - export des données et suppression du compte par la cliente.
- **Sans `config.js` rempli**, l'espace client en ligne est désactivé et le site fonctionne comme avant.

## Mise en service (environ 1 heure)

### 1. Base de données Supabase
1. Créez un projet sur https://supabase.com (offre gratuite).
2. **SQL Editor** → collez tout le fichier `supabase/migrations/20261210000000_espace_client.sql` → **Run**.
3. **Authentication → URL Configuration** :
   - *Site URL* : `https://chrispremier07-star.github.io/Cosm-tique/` ;
   - ajoutez la même adresse dans *Redirect URLs*.
4. **Authentication → Providers → Email** :
   - activez *Confirm email* ;
   - *Minimum password length* : 10 ;
   - *Password requirements* : lettres et chiffres.
5. **Authentication → SMTP Settings** : branchez un service d'envoi, par exemple Brevo (gratuit, 300 e-mails par jour). Sans lui, Supabase n'envoie qu'un très petit nombre d'e-mails de confirmation par heure, ce qui convient aux tests seulement.
6. **Project Settings → API** : copiez *Project URL* et la clé *anon public* dans `config.js`, ainsi que l'adresse du site dans `siteUrl`.
7. Donnez-vous les droits d'administratrice. Créez d'abord votre compte sur le site, puis exécutez dans le SQL Editor :
   ```sql
   insert into public.admins (user_id) select id from auth.users where email = 'mercycaresauthentique@gmail.com';
   ```

### 2. Mise en ligne du site (GitHub Pages)
Settings → Pages → *Deploy from a branch* → `main`, dossier `/ (root)`.

### 3. Notifications du navigateur
1. Générez une paire de clés : `npx web-push generate-vapid-keys`.
2. Mettez la clé **publique** dans `config.js` (`vapidPublicKey`).
3. Installez la CLI Supabase puis :
   ```bash
   supabase login
   supabase link --project-ref VOTRE_REF
   supabase secrets set SITE_URL=https://chrispremier07-star.github.io/Cosm-tique/ \
     DISPATCH_SECRET=$(openssl rand -hex 32) \
     VAPID_PUBLIC_KEY=... VAPID_PRIVATE_KEY=... VAPID_SUBJECT=mailto:mercycaresauthentique@gmail.com
   supabase functions deploy dispatch
   ```
4. **Database → Webhooks → Create** :
   - table `outbox`, événement *Insert* ;
   - type *Supabase Edge Function* `dispatch`, méthode POST ;
   - en-tête `x-dispatch-secret` = la valeur de `DISPATCH_SECRET`.
5. Reprise automatique des envois en échec : **Database → Extensions**, activez `pg_cron` et `pg_net`, puis exécutez :
   ```sql
   select cron.schedule('mc-dispatch', '*/5 * * * *', $$
     select net.http_post(
       url := 'https://VOTRE_REF.supabase.co/functions/v1/dispatch',
       headers := jsonb_build_object('x-dispatch-secret', 'VOTRE_DISPATCH_SECRET', 'Content-Type', 'application/json'),
       body := '{}'::jsonb)
   $$);
   ```

Sur iPhone, les notifications du navigateur ne fonctionnent que si le site a été ajouté à l'écran d'accueil (Safari → Partager → Sur l'écran d'accueil).

### 4. WhatsApp (API WhatsApp Business de Meta)
1. Sur https://business.facebook.com, créez une application *WhatsApp* et vérifiez l'entreprise.
2. Ajoutez le numéro de la boutique et notez son *Phone number ID*. Créez un *utilisateur système* avec un jeton permanent (autorisation `whatsapp_business_messaging`).
3. Créez deux modèles de message en français :
   - `mc_suivi_commande` (catégorie *Utilitaire*) : `{{1}} — {{2}}` ;
   - `mc_actualite` (catégorie *Marketing*) :
     - corps : `{{1}} : {{2}} Répondez STOP pour ne plus recevoir nos messages.` ;
     - bouton *URL* « Se désabonner » vers `https://chrispremier07-star.github.io/Cosm-tique/#desabonnement-{{1}}`.
4. Déployez le webhook :
   ```bash
   supabase secrets set WA_TOKEN=... WA_PHONE_ID=... WA_APP_SECRET=... WA_VERIFY_TOKEN=$(openssl rand -hex 16)
   supabase functions deploy whatsapp-webhook
   ```
5. Dans Meta → WhatsApp → Configuration :
   - *Callback URL* : `https://VOTRE_REF.supabase.co/functions/v1/whatsapp-webhook` ;
   - *Verify token* : la valeur de `WA_VERIFY_TOKEN` ;
   - abonnez-vous au champ `messages`.

Les messages WhatsApp hors conversation ouverte par la cliente sont facturés par Meta, selon la catégorie du modèle.

## Tests
```bash
cd tests/db && npm install && node test.mjs   # 74 vérifications de sécurité sur un Postgres local
```

## À savoir
- Aucun paiement n'est encaissé sur le site : le paiement Mobile Money est demandé par la boutique après confirmation sur WhatsApp.
- Les prix font foi dans la table `products` (base) ; gardez-les identiques à `const P` dans `index.html`. Les frais de livraison sont dans `ship_zones` et `const ZONES`.
- Ne mettez jamais la clé `service_role` ni la clé privée VAPID dans `config.js` ou dans le dépôt.
