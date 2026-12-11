-- Restore the production signup RPC in canonical migration history.
-- The original entitlement migration protected this function's ACL but omitted
-- its body, making clean database builds depend on an undocumented live object.
-- Keep behavior identical to the recovered production definition; hardening is
-- deliberately a separate reviewed change.
CREATE OR REPLACE FUNCTION public.signup_company(
  p_company text,
  p_site text,
  p_name text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public
AS $$
DECLARE
  uid uuid := auth.uid();
  cid uuid;
  sid uuid;
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'Not signed in';
  END IF;

  IF EXISTS (SELECT 1 FROM public.profiles WHERE id = uid) THEN
    RAISE EXCEPTION 'Account already set up';
  END IF;

  INSERT INTO public.companies (name)
  VALUES (p_company)
  RETURNING id INTO cid;

  INSERT INTO public.sites (company_id, name)
  VALUES (cid, coalesce(nullif(p_site, ''), 'Main site'))
  RETURNING id INTO sid;

  INSERT INTO public.profiles (id, company_id, full_name, role)
  VALUES (uid, cid, p_name, 'owner');

  INSERT INTO public.user_sites (user_id, site_id, company_id)
  VALUES (uid, sid, cid);

  RETURN cid;
END
$$;

REVOKE ALL ON FUNCTION public.signup_company(text, text, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.signup_company(text, text, text)
  TO authenticated, service_role;
