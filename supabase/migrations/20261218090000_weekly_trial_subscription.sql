-- Pro becomes a weekly subscription ($2.99/week after a 3-day free trial),
-- replacing the one-time lifetime purchase. No lifetime purchase was ever
-- completed, so nothing is migrated.
--
-- Access now ends at current_period_end unless Stripe says the subscription
-- renewed. pocket-verify-purchase re-reads the subscription from Stripe and
-- moves current_period_end forward; without a renewal, access simply lapses.
-- No webhook is involved. A null current_period_end (an admin grant) never
-- lapses.

alter table pocket.purchases add column if not exists stripe_subscription_id text;
alter table pocket.purchases add column if not exists trial boolean not null default false;
create index if not exists purchases_subscription_idx on pocket.purchases (stripe_subscription_id)
  where stripe_subscription_id is not null;

create or replace function pocket.has_pro_access()
returns boolean
language sql
stable
security definer
set search_path to 'pocket', 'extensions'
as $$
  select auth.uid() is not null
     and exists (
       select 1 from pocket.profiles
       where id = auth.uid()
         and is_pro
         and (current_period_end is null or current_period_end > now())
     );
$$;

-- One free trial per account: once an account has had a subscription, the
-- trial toggle is not offered again (pocket-checkout enforces the same rule).
create or replace function pocket.get_my_trial_eligible()
returns boolean
language sql
stable
security definer
set search_path to 'pocket', 'extensions'
as $$
  select auth.uid() is null
      or not exists (
        select 1 from pocket.purchases
        where user_id = auth.uid() and stripe_subscription_id is not null
      );
$$;
revoke execute on function pocket.get_my_trial_eligible() from public;
grant execute on function pocket.get_my_trial_eligible() to anon, authenticated, service_role;
