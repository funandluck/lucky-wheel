# Wild Deuce Poker: setup guide

A video poker app (website + installable app) with player accounts, coins added by the dealer,
and an admin panel. Coins are for this game only and have no cash value.

## What's inside
| File | What it is |
|---|---|
| `index.html` | Player app: demo screen → sign up / log in → game → "Add coins: Contact dealer" page |
| `admin.html` | Admin panel: add/remove coins, set to 0, block players |
| `supabase/schema.sql` | The whole database + game engine (cards are dealt on the server, so nobody can cheat) |
| `config.js` | Your Supabase keys go here |
| `common.js`, `style.css` | Shared code and design |
| `sw.js`, `*.webmanifest`, icons | Make it installable on phones, iPads and tablets |

## 1 · Create the backend (free, ~5 minutes)
1. Make a free account at **supabase.com** → **New project**.
2. **Authentication → Sign In / Providers → Email**: turn **OFF "Confirm email"** (players sign up with just username + password).
3. **SQL Editor → New query** → paste all of `supabase/schema.sql` → **Run**.
4. **Project Settings → API Keys**: copy the **Publishable key** (`sb_publishable_...`) and your **Project URL** into `config.js` (open it with Notepad).

## 2 · Put the site online
Any static hosting works. Easiest: **app.netlify.com/drop** → drag the whole folder.
(GitHub Pages, Vercel or Cloudflare Pages work too.) HTTPS is required for installing.

## 3 · Make yourself admin
1. Open your site, tap **PLAY**, create your own account (e.g. `boss`).
2. In Supabase **SQL Editor** run:
   ```sql
   update public.profiles set is_admin = true where username = 'boss';
   ```
3. Open `https://your-site/admin.html` and log in with the same username and password.

## 4 · Install as an app
- **Android / Chrome / desktop**: tap **Install** in the app (or browser menu → Install app).
- **iPhone / iPad**: open in **Safari** → Share → **Add to Home Screen**.
The player app and the admin panel install as two separate apps.

## How the flow works
1. A visitor sees the demo and taps **PLAY** → creates an account → starts with **0 coins**.
2. He taps **+** → the **Add coins** page tells him to **Contact dealer**. He reaches you the way you tell your players (in person, WhatsApp…) and gives you his username.
3. You open the admin panel → **Players** → finds the username → types the amount → **+ Add**.
4. The coins show up in the player's app by themselves (it checks every 15 seconds and when the app is reopened).

## Game rules
- **Bets:** 0.25, 0.5, 1 or 2 coins per hand (max 2).
- **Wild card:** only the joker is wild (deuces are normal cards).
- **Paytable (per 1 coin):** natural royal 400 · five of a kind 100 · wild royal 50 · straight flush 25 · four of a kind 10 · full house 3.5 · flush 2.5 · straight 1.5 · three of a kind 1 · two pair 0.5.
- With this paytable players get back about 39% over the long run (simulated, 150,000 hands with near-perfect play). Short sessions swing up and down.
- **Double up:** after any win the player can double. The dealer draws 2 cards and keeps the higher one (both are shown); the player picks 1 of 4 face-down cards. Higher than the dealer doubles the win; same or lower loses it. The rule is written on screen. The player wins about 30% of doubles. Max 5 doubles in a row.
- To change the paytable, edit `pay()` in `schema.sql` **and** `PAY` in `common.js`.

## Good to know
- Every coin change by the admin is logged in `credit_log`.
- Free Supabase projects pause after a week with no activity. Data is kept; open the project in Supabase and click **Resume**. Paid plans never pause.
- Store apps: wrap this folder with **Capacitor** to publish to Google Play / App Store. Check each store's rules for casino-style games first.
