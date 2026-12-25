-- verify_admin_pin hands out a full console session for the PIN alone. The app
-- signs in with verify_admin (password and PIN) and never calls this one, so
-- leaving it open only made the password optional for an attacker.
revoke execute on function pocket.verify_admin_pin(text) from public, anon, authenticated;
