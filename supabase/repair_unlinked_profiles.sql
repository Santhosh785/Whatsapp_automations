-- ============================================================
-- One-off repair: link any auth user whose profile is missing or
-- whose profile.account_id is NULL to a freshly-created personal
-- account with the 'owner' role.
--
-- Why this is needed: handle_new_user() (migration 017) bootstraps
-- an account + profile on signup, but swallows any error
-- (EXCEPTION WHEN OTHERS THEN RETURN NEW). If that bootstrap failed,
-- the auth user is left with no account-linked profile, and every
-- account-scoped API route returns
--   "Your profile is not linked to an account."
--
-- Run this in Supabase Dashboard -> SQL Editor (runs as the
-- postgres role, so it bypasses RLS). Idempotent: re-running only
-- touches still-unlinked users.
-- ============================================================
DO $$
DECLARE
  r RECORD;
  v_account_id UUID;
BEGIN
  -- (A) Profiles that exist but have no account_id.
  FOR r IN
    SELECT p.user_id, p.full_name, p.email
    FROM public.profiles p
    WHERE p.account_id IS NULL
  LOOP
    INSERT INTO public.accounts (name, owner_user_id)
    VALUES (COALESCE(NULLIF(r.full_name, ''), r.email, 'My account'), r.user_id)
    ON CONFLICT (owner_user_id) DO UPDATE SET name = accounts.name
    RETURNING id INTO v_account_id;

    UPDATE public.profiles
    SET account_id = v_account_id, account_role = 'owner'
    WHERE user_id = r.user_id;

    RAISE NOTICE 'Linked existing profile % to account %', r.user_id, v_account_id;
  END LOOP;

  -- (B) Auth users with no profile row at all.
  FOR r IN
    SELECT u.id AS user_id,
           u.email,
           COALESCE(u.raw_user_meta_data->>'full_name', '') AS full_name
    FROM auth.users u
    LEFT JOIN public.profiles p ON p.user_id = u.id
    WHERE p.user_id IS NULL
  LOOP
    INSERT INTO public.accounts (name, owner_user_id)
    VALUES (COALESCE(NULLIF(r.full_name, ''), r.email, 'My account'), r.user_id)
    ON CONFLICT (owner_user_id) DO UPDATE SET name = accounts.name
    RETURNING id INTO v_account_id;

    INSERT INTO public.profiles (user_id, full_name, email, account_id, account_role)
    VALUES (r.user_id, r.full_name, r.email, v_account_id, 'owner');

    RAISE NOTICE 'Created profile + account for user %', r.user_id;
  END LOOP;
END $$;

-- Verify: every auth user should now have a linked profile (0 rows = good).
SELECT u.id, u.email
FROM auth.users u
LEFT JOIN public.profiles p ON p.user_id = u.id
WHERE p.user_id IS NULL OR p.account_id IS NULL;
