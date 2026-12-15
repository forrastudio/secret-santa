# Secret Santa

Gift exchange site by mypocketsite.online. One organizer runs many exchanges; members join from a link.

| File | What it is |
|---|---|
| `site/index.html` | The whole site |
| `site/config.js` | Supabase project URL and publishable key. Never put the secret key here |
| `site/invite.png` | Picture shown when the link is pasted in a chat |
| `site/art/` | Ready-made pictures of the drawings, so pages load and scroll quickly |
| `tools/` | Redraws `site/art` from the source drawings. Not published |
| `setup.sql` | Database setup. Paste all of it in Supabase > SQL Editor > Run. Safe to run again |
| `netlify.toml` | Tells Netlify to serve the `site` folder |

## Branches
- `dev`: every change goes here first. Free to deploy on Netlify.
- `main`: the live site. Each push to it is a production deploy.

## Put dev live
```
git switch main && git merge dev && git push && git switch dev
```

## Good to know
- With `config.js` empty, the site runs a preview with made-up groups.
- Each exchange can have its own ending, like `/SouthAd2026` (Organizer > Your link). The original `?g=` link keeps working.
- Tables are locked. The browser can only call the `kk_` functions, so pairs stay secret.
- Organizers reset their own password with a recovery code. If someone lost both, run `select kk__owner_reset('Organizer name');` in Supabase > SQL Editor and send them the new code, after checking it's really them.

## Before selling
1. Unlock codes for new organizers
2. Privacy note, and a way to clear old exchanges
3. A database plan that never pauses
