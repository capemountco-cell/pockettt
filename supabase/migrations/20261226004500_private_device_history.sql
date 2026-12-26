-- A device id is what the app uses to say whose history a row is, and these
-- policies let anyone list every device id with what it saved, liked and saw
-- (and rewrite what it saw). The app reads and writes all three through
-- SECURITY DEFINER functions, so nothing needs the direct access.
drop policy if exists "anon read saved_sites" on pocket.saved_sites;
drop policy if exists "anon read interactions" on pocket.interactions;
drop policy if exists "device manages own seen rows" on pocket.seen_sites;
