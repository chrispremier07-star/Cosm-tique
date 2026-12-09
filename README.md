# Mercy Cares — Boutique en ligne

Site e-commerce de la maison de beauté Mercy Cares (Riviera Palmeraie, Abidjan) : catalogue, recherche, fiches produits, panier, commande avec livraison à Abidjan et paiement Mobile Money, envoi de la commande sur WhatsApp, espace client et diagnostic beauté.

## Structure
- `index.html` : le site complet (HTML, CSS et JavaScript, sans dépendance ni étape de build).
- `img/` : photos des produits (WebP).

## Mise en ligne
Site statique : il suffit de servir le dossier tel quel (GitHub Pages, Netlify, Vercel…).
Avec GitHub Pages : Settings → Pages → Branch `main`, dossier `/ (root)`.

## À savoir
- Les données client (panier, commandes, profil) sont stockées dans le navigateur (localStorage).
- Les commandes sont transmises à Mercy Cares par WhatsApp ; aucun paiement n'est encaissé sur le site.
- Prix et frais de livraison indicatifs, à confirmer par Mercy Cares (voir `const P` et `const ZONES` dans `index.html`).
