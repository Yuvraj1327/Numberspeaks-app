-- =============================================================================
-- Numberspeaks — RM Surplus: post-migration check, PART B (behaviour, rolled back)
-- =============================================================================
-- OPTIONAL and for STAGING first. Run Part A (rm_surplus_staging_verify.sql) before this.
-- Paste the WHOLE file into the Supabase SQL Editor and press Run. Plain SQL only.
--
-- It is ONE statement (a DO block). It creates two throw-away accounts and some test rows, proves RLS /
-- immutability / the audit guard, and then ENDS WITH AN INTENTIONAL ERROR that rolls everything back, so
-- nothing is ever kept. Reading the result:
--     ERROR: RM_VERIFY_OK ...      = all checks passed (the "error" is the rollback — that is expected)
--     ERROR: FAIL: ...             = a real failure; the message says which check
-- It never reads or changes an existing row. If your project refuses to insert into auth.users, skip it.
-- =============================================================================
do $verify$
declare
    owner_a uuid := gen_random_uuid();
    owner_b uuid := gen_random_uuid();
    n integer;
begin
    insert into auth.users (id) values (owner_a), (owner_b);
    insert into public.rm_master_surplus_imports (owner_id, file_name, file_hash) values (owner_a, 'verify.pdf', 'h'), (owner_b, 'verify.pdf', 'h');
    insert into public.rm_audit_log (owner_id, event) values (owner_a, 'verify'), (owner_b, 'verify');
    insert into public.rm_transferable_exports (owner_id, report_id, export_number, file_name, content_hash, user_count, total_amount, lines)
        values (owner_a, gen_random_uuid(), 1, 'v.pdf', 'h', 1, 100, '[]'::jsonb);

    -- B1: the audit trail survives deleting the account that owns it
    delete from auth.users where id = owner_b;
    select count(*) into n from public.rm_audit_log where owner_id = owner_b;
    if n <> 1 then raise exception 'FAIL: B1 the audit log lost its row when the account was deleted'; end if;

    -- B2: nobody (not even this role) can edit, delete or truncate the audit log
    begin update public.rm_audit_log set event = 'tampered'; raise exception 'FAIL: B2 UPDATE on rm_audit_log succeeded';
    exception when others then if sqlerrm like 'FAIL:%' then raise; end if; end;
    begin delete from public.rm_audit_log; raise exception 'FAIL: B2 DELETE on rm_audit_log succeeded';
    exception when others then if sqlerrm like 'FAIL:%' then raise; end if; end;
    begin truncate public.rm_audit_log; raise exception 'FAIL: B2 TRUNCATE on rm_audit_log succeeded';
    exception when others then if sqlerrm like 'FAIL:%' then raise; end if; end;

    -- B3: master import is once-only and immutable; a generated export is immutable
    begin insert into public.rm_master_surplus_imports (owner_id, file_name, file_hash) values (owner_a, 'second.pdf', 'h2');
          raise exception 'FAIL: B3 a second master import was accepted';
    exception when unique_violation then null; end;
    begin update public.rm_master_surplus_imports set file_hash = 'tampered' where owner_id = owner_a;
          raise exception 'FAIL: B3 the master import record could be edited';
    exception when others then if sqlerrm like 'FAIL:%' then raise; end if; end;
    begin update public.rm_transferable_exports set total_amount = 999 where owner_id = owner_a;
          raise exception 'FAIL: B3 a generated export could be edited';
    exception when others then if sqlerrm like 'FAIL:%' then raise; end if; end;

    -- B4: row level security as a signed-in user (auth.uid() = owner_a)
    perform set_config('request.jwt.claim.sub', owner_a::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', owner_a::text, 'role', 'authenticated')::text, true);
    execute 'set local role authenticated';
    if auth.uid() is distinct from owner_a then raise exception 'FAIL: B4 auth.uid() does not return the signed-in user'; end if;
    select count(*) into n from public.rm_audit_log where owner_id <> owner_a;
    if n <> 0 then raise exception 'FAIL: B4 RLS leaks % audit row(s) of another account', n; end if;
    select count(*) into n from public.rm_master_surplus_imports where owner_id <> owner_a;
    if n <> 0 then raise exception 'FAIL: B4 RLS leaks another account''s master import'; end if;
    select count(*) into n from public.rm_transferable_exports where owner_id <> owner_a;
    if n <> 0 then raise exception 'FAIL: B4 RLS leaks another account''s export'; end if;
    select count(*) into n from public.rm_audit_log where owner_id = owner_a;
    if n <> 1 then raise exception 'FAIL: B4 the owner cannot read their own audit row'; end if;
    begin insert into public.rm_audit_log (owner_id, event) values (gen_random_uuid(), 'forged');
          raise exception 'FAIL: B4 inserted an audit row for another account';
    exception when others then if sqlerrm like 'FAIL:%' then raise; end if; end;
    update public.rm_audit_log set event = 'x' where owner_id = owner_a;
    get diagnostics n = row_count;
    if n > 0 then raise exception 'FAIL: B4 a signed-in user edited an audit row'; end if;
    execute 'reset role';

    raise exception 'RM_VERIFY_OK: all behaviour checks passed. This error is intentional - it rolls back every test row.';
end
$verify$;
