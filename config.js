// Configuration publique de l'espace client Mercy Cares.
// Ces valeurs sont faites pour être visibles dans le navigateur : la clé « anon » de Supabase
// ne donne accès qu'à ce que les règles de sécurité de la base autorisent (Row Level Security).
// Ne mettez JAMAIS ici la clé « service_role » ni la clé privée VAPID.
// Tant que supabaseUrl et supabaseAnonKey sont vides, le site fonctionne sans comptes clients.
window.MC_CONFIG = {
  supabaseUrl: '',        // ex. 'https://abcdefghijkl.supabase.co'
  supabaseAnonKey: '',    // Supabase → Project Settings → API → anon public
  vapidPublicKey: '',     // clé publique VAPID (notifications du navigateur)
  siteUrl: ''             // ex. 'https://chrispremier07-star.github.io/Cosm-tique/'
};
