# Secret Santa

Gift exchange site by mypocketsite.online. One organizer runs many exchanges; members join from a link.

| File | What it is |
|---|---|
| `site/index.html` | The whole site |
| `site/config.js` | Supabase project URL and publishable key. Never put the secret key here |
| `site/invite.png` | Picture shown when the link is pasted in a chat |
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
- Tables are locked. The browser can only call the `kk_` functions, so pairs stay secret.
- There is no organizer password reset yet.

## Before selling
1. Unlock codes for new organizers
2. Organizer password reset
3. Privacy note, and a way to clear old exchanges
4. A database plan that never pauses
