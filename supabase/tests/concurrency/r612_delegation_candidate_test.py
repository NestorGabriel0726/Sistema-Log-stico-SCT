"""Local-only M83 delegation proof; historical fixture untouched.

Separate committed RPC calls for revocation; exact persisted row comparison.
Granular designation tests preserve exclusivity, audit and ACLs.
The existing CI stack cleanup removes the synthetic committed fixture.
"""
import json
from pathlib import Path

from r612_invitation_concurrency_test import DSN, auth, scalar
from fase_e1b2_multisession_concurrency_test import run_sql

ADMIN = "d3100000-0000-4000-8000-000000000001"
CAP = "d3100000-0000-4000-8000-000000000003"
HELP = "d3100000-0000-4000-8000-000000000004"
OUTSIDE = "d3100000-0000-4000-8000-000000000008"
EVENT = "d3200000-0000-4000-8000-000000000001"
V1 = "d3300000-0000-4000-8000-000000000001"
V2 = "d3300000-0000-4000-8000-000000000002"
P1 = "d3400000-0000-4000-8000-000000000001"
P2 = "d3400000-0000-4000-8000-000000000002"
A1 = "d3600000-0000-4000-8000-000000000005"
A2 = "d3600000-0000-4000-8000-000000000006"


def rpc(user, expr, denied=None):
    result = run_sql(DSN, f"{auth(user)} SELECT ({expr})->>'success';")
    if denied:
        assert result.returncode != 0 and denied in result.stderr, "R612 expected rejection missing"
    else:
        assert result.returncode == 0 and result.stdout.strip() == "true", "R612 RPC failed"


def revoke(user, assignment, denied=None):
    rpc(user, f"public.revoke_event_access('{assignment}')", denied)


def assignment_row(assignment):
    return json.loads(scalar(f"SELECT to_jsonb(a) FROM public.access_assignments a WHERE id='{assignment}'"))


def designate(user, vehicle, captain=None, helper=None, denied=None):
    def arg(value):
        return f"'{value}'::uuid" if value else "NULL::uuid"
    rpc(user, f"public.assign_vehicle_staff('{EVENT}','{vehicle}',NULL,NULL,{arg(captain)},{arg(helper)})", denied)


def slots():
    return json.loads(scalar(f"""SELECT json_agg(json_build_array(
        operational_captain_person_id,operational_helper_person_id) ORDER BY id)
        FROM public.vehicles WHERE id IN ('{V1}','{V2}')"""))


def all_vehicle_rows():
    return scalar(f"""SELECT jsonb_agg(to_jsonb(v) ORDER BY id) FROM public.vehicles v
        WHERE event_id='{EVENT}'""")


def access_state():
    # Full rows rather than counts, including historical assignments and links.
    return scalar("""SELECT jsonb_build_array(
       (SELECT jsonb_agg(to_jsonb(a) ORDER BY a.id) FROM public.access_assignments a),
       (SELECT jsonb_agg(to_jsonb(e) ORDER BY to_jsonb(e)::text) FROM public.access_assignment_events e),
       (SELECT jsonb_agg(to_jsonb(v) ORDER BY to_jsonb(v)::text) FROM public.access_assignment_vehicles v),
       (SELECT jsonb_agg(to_jsonb(p) ORDER BY to_jsonb(p)::text) FROM public.access_assignment_permissions p),
       (SELECT jsonb_agg(to_jsonb(s) ORDER BY to_jsonb(s)::text) FROM public.event_staff s))""")


def reset_slots(captain=None, helper=None):
    designate(ADMIN, V1)
    designate(ADMIN, V2)
    designate(ADMIN, V1, captain, helper)
    assert slots() == [[captain, helper], [None, None]]


def repeat_revocation(assignment, historical):
    revoke(ADMIN, assignment)
    first = assignment_row(assignment)
    assert first["revoked_at"] is not None
    # Independent transactions; no sleep or timing-based acceptance threshold.
    revoke(ADMIN, assignment)
    second = assignment_row(assignment)
    if historical:
        assert first["revoked_at"] != second["revoked_at"], "R612 historical timestamp rewrite not reproduced"
        assert {k:v for k,v in first.items() if k not in ("revoked_at","updated_at")} == {
            k:v for k,v in second.items() if k not in ("revoked_at","updated_at")}
        print("R612_REVOKE_HISTORICAL repeated_timestamp_changed=true")
    else:
        assert first == second, "R612 repeated revocation changed persisted history"
        revoke(OUTSIDE, assignment, "PERMISSION_DENIED")
        assert assignment_row(assignment) == first
        print("PASS: R612_REVOKE_CANDIDATE first_timestamp_preserved=true full_row_equal=true outsider_denied=true")


def granular(historical):
    access = access_state()
    for user, initial, target in [
        (CAP, (None,P1), (P1,None)),
        (HELP, (P1,None), (None,P1)),
    ]:
        reset_slots(*initial)
        before = all_vehicle_rows()
        if historical:
            designate(user,V2,*target)
            assert slots() == [[None,None],list(target)], "R612 cross-role cleanup not reproduced"
            print("R612_DESIGNATE_HISTORICAL opposite_role_cleared=true")
        else:
            designate(user,V2,*target,denied="PERMISSION_DENIED")
            assert all_vehicle_rows() == before, "R612 denied call mutated vehicle rows"
            print("PASS: R612_DESIGNATE_CANDIDATE opposite_role_denied=true rows_unchanged=true")
    if not historical:
        for user, same in [(CAP,(P1,None)),(HELP,(None,P1))]:
            reset_slots(*same)
            designate(user,V2,*same)
            assert slots() == [[None,None],list(same)]
            print("PASS: R612_DESIGNATE_CANDIDATE same_role_move=true")
        reset_slots(None,P1)
        designate(ADMIN,V2,P1,None)
        assert slots() == [[None,None],[P1,None]]
        reset_slots(P1,None)
        designate(ADMIN,V2,None,P1)
        assert slots() == [[None,None],[None,P1]]
        print("PASS: R612_DESIGNATE_CANDIDATE admin_cross_role_both_directions=true")
    assert access_state() == access, "R612 designation modified access grants"
    print("PASS: R612_DESIGNATE access_catalog_unchanged=true")


def catalog(target):
    return scalar(f"SELECT encode(sha256(convert_to(to_jsonb(p)::text,'UTF8')),'hex') FROM pg_proc p WHERE oid={target}")


def metadata(target):
    return scalar(f"SELECT (to_jsonb(p)-'prosrc')::text FROM pg_proc p WHERE oid={target}")


def candidate(target, expected, old, new, exercise):
    assert scalar(f"SELECT encode(sha256(convert_to(pg_get_functiondef({target}),'UTF8')),'hex')") == expected
    original = scalar(f"SELECT pg_get_functiondef({target})")
    assert original.count(old) == 1, "R612 exact source anchor drift"
    before, meta = catalog(target), metadata(target)
    try:
        scalar(original.replace(old,new,1))
        assert metadata(target) == meta and catalog(target) != before
        exercise()
    finally:
        scalar(original)
        assert catalog(target) == before, "R612 exact catalog rollback failed"
        print("PASS: R612_DELEGATION_CANDIDATE exact_rollback=true")


def main():
    assert scalar("SELECT count(*)::text||'|'||max(version) FROM supabase_migrations.schema_migrations") == "83|20261213005021"
    assert scalar("SELECT (to_regnamespace('sct_session_private') IS NULL)::text") == "true"
    assert scalar(f"SELECT count(*) FROM auth.users WHERE id='{ADMIN}'") == "0"
    source = (Path(__file__).resolve().parents[1] / "fase_d3_assign_vehicle_staff_test.sql").read_text(encoding="utf-8")
    start = source.index("DO $$")
    end = source.index("END;\n$$;",start)+len("END;\n$$;")
    scalar(source[start:end])
    repeat_revocation(A1, True)
    candidate("'public.revoke_event_access(uuid)'::regprocedure",
        "311cf2a8a8400f5282b300cf0bf852c77f48cc86367220f6422d54d028285095",
        "SET revoked_at = pg_catalog.now(), updated_at = pg_catalog.now()\n    WHERE id = p_assignment_id;",
        "SET revoked_at = pg_catalog.now(), updated_at = pg_catalog.now()\n    WHERE id = p_assignment_id AND revoked_at IS NULL;",
        lambda: repeat_revocation(A2, False))

    granular(True)
    anchor = "    -- 8. Remover designações anteriores conflitantes da(s) mesma(s) pessoa(s) em outros veículos do evento"
    guard = """    -- Cross-role removal requires permission for the role being cleared.
    -- All event vehicles are already locked in canonical order.
    IF NOT (v_is_admin OR v_is_coord OR v_can_manage_staff) THEN
        IF NOT v_can_designate_helper AND EXISTS (
            SELECT 1 FROM public.vehicles
            WHERE event_id=p_event_id AND id<>p_vehicle_id
              AND operational_helper_person_id=p_captain_person_id
        ) THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
        IF NOT v_can_designate_captain AND EXISTS (
            SELECT 1 FROM public.vehicles
            WHERE event_id=p_event_id AND id<>p_vehicle_id
              AND operational_captain_person_id=p_helper_person_id
        ) THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
    END IF;

"""
    candidate("'public.assign_vehicle_staff(uuid,uuid,uuid,uuid,uuid,uuid)'::regprocedure",
        "fa861ac353df81684edd9e81df671578013d80d801b0bc36a1e300b850c49aeb",
        anchor,guard+anchor,lambda: granular(False))
    assert scalar("SELECT count(*)::text||'|'||max(version) FROM supabase_migrations.schema_migrations") == "83|20261213005021"
    print("PASS: R612_DELEGATION historical_and_candidate_proofs")


if __name__ == "__main__":
    main()
