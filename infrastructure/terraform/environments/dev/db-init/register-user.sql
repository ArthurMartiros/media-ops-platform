-- Register one existing Cognito user in the media-api `users` table.
--
-- Run by the media-api-register-user ECS task (register-user.tf) as
-- media_api_migrator, which owns the table. Input comes only from the
-- environment variables REG_USER_ID (Cognito `sub`) and REG_EMAIL; psql
-- passes them to the server as quoted literals (:'var'), never as SQL text.
--
-- Idempotent and non-destructive:
--   - new id                        -> inserted (display_name, disabled and
--                                      timestamps take their defaults)
--   - existing id, identical email  -> no change, success
--   - existing id, different email  -> no change, error (exit non-zero)
-- Never UPDATEs or DELETEs, and never touches media or access_grants.

\set ON_ERROR_STOP on
\set VERBOSITY terse
\set SHOW_CONTEXT never

\getenv reg_user_id REG_USER_ID
\getenv reg_email REG_EMAIL

-- Hand the values to the DO block as transaction-local settings.
BEGIN;
-- \gset stores the (echoed) results in psql variables instead of printing.
SELECT set_config('media_api_register.user_id', :'reg_user_id', true) AS reg_set_user_id,
       set_config('media_api_register.email', :'reg_email', true) AS reg_set_email \gset

DO $register$
DECLARE
  v_id       text := current_setting('media_api_register.user_id');
  v_email    text := current_setting('media_api_register.email');
  v_inserted text;
  v_existing text;
BEGIN
  -- Cognito `sub`: a lowercase UUID.
  IF v_id !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    RAISE EXCEPTION 'REG_USER_ID is not a lowercase Cognito sub (UUID)';
  END IF;
  -- One @, no whitespace or control characters, within the column limit.
  IF char_length(v_email) > 320
     OR v_email !~ '^[^@[:space:][:cntrl:]]+@[^@[:space:][:cntrl:]]+\.[^@[:space:][:cntrl:]]+$' THEN
    RAISE EXCEPTION 'REG_EMAIL is not a valid email address';
  END IF;

  INSERT INTO public.users (id, email)
  VALUES (v_id, v_email)
  ON CONFLICT (id) DO NOTHING
  RETURNING id INTO v_inserted;

  IF v_inserted IS NOT NULL THEN
    RAISE NOTICE 'register-user: inserted user %', v_id;
    RETURN;
  END IF;

  SELECT email INTO v_existing FROM public.users WHERE id = v_id;
  IF v_existing IS DISTINCT FROM v_email THEN
    -- The existing email is not printed.
    RAISE EXCEPTION 'register-user: user % already exists with a different email; nothing changed', v_id;
  END IF;
  RAISE NOTICE 'register-user: user % already registered with this email; nothing changed', v_id;
END
$register$;

COMMIT;
