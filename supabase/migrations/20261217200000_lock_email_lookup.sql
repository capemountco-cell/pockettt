-- get_user_id_by_email was callable by anon: anyone could test whether an
-- email has an account in this project (whose auth users are shared with other
-- apps) and learn its user id. Nothing in the client calls it.
revoke execute on function pocket.get_user_id_by_email(text) from public, anon, authenticated;
grant execute on function pocket.get_user_id_by_email(text) to service_role;
