"""Authenticated PostgREST contract smoke for the remote operational UI."""
import subprocess
import urllib.parse
from financial_api_smoke import ROOT, DSN, local_key, signup, request

PREFIX="e2050000-0000-4000-8000-"
EVENT,DAY,BUS,TARGET,STOP = [PREFIX+f"{n:012}" for n in (4,5,7,9,10)]


def main():
    key=local_key()
    admin,token=signup(key,"admin205@example.test")
    helper,helper_token=signup(key,"helper205@example.test")
    fixture=(ROOT/"supabase/tests/concurrency/e203_fixture.inc").read_text()
    fixture=fixture[fixture.index("INSERT INTO public.profiles"):]
    fixture=fixture.replace("e2030000","e2050000").replace("admin203@","admin205@").replace("helper203@","helper205@").replace("'E203'","'E205'")
    fixture=fixture.replace(PREFIX+"000000000001",admin).replace(PREFIX+"000000000002",helper)
    fixture+=f"""\nINSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
      VALUES ('{TARGET}','{EVENT}','Target','BUS',40,1,'ACTIVE');
      INSERT INTO public.vehicle_stops(id,vehicle_id,name,sequence) VALUES ('{STOP}','{TARGET}','Pickup',1);
      UPDATE public.vehicles SET local_capacity=1 WHERE id='{BUS}';"""
    subprocess.run(["psql",DSN,"-v","ON_ERROR_STOP=1","-q"],input=fixture,text=True,check=True,capture_output=True)
    def rpc(name,payload,who=token,rejected=None):
        return request(key,"/rest/v1/rpc/"+name,token=who,payload=payload,rejected=rejected)
    people=[
      {"id":"guardian","name":"Guardian API","category":"ADULT","day_ids":[DAY],
       "allocations":[{"event_day_id":DAY,"amount_cents":10000}]},
      {"name":"Child API","category":"COLO","birth_date":"2026-01-01","document_type":"CPF",
       "document_number":"20501","responsible_passenger_id":"guardian","day_ids":[DAY]},
      {"name":"Sub API","category":"ADULT","day_ids":[DAY],
       "allocations":[{"event_day_id":DAY,"amount_cents":10000}]},
    ]
    group=rpc("create_passage_group",{"p_event_id":EVENT,"p_buyer_name":"Operations API",
      "p_paid_cents":20000,"p_payment_method":"PIX","p_passengers":people})
    assert group["success"]
    people_query="/rest/v1/event_passengers?"+urllib.parse.urlencode({"select":"id,full_name_snapshot,responsible_passenger_id","event_id":"eq."+EVENT})
    pax={p["full_name_snapshot"]:p for p in request(key,people_query,token=token)}
    guardian,child,sub=[pax[name]["id"] for name in ("Guardian API","Child API","Sub API")]
    assert pax["Child API"]["responsible_passenger_id"]==guardian
    def put(p,b,stop=None,who=token,rejected=None):
        return rpc("allocate_passenger_for_day",{"p_passenger_id":p,"p_event_day_id":DAY,"p_vehicle_id":b,"p_stop_id":stop},who,rejected)
    put(guardian,BUS,who=helper_token,rejected="PERMISSION_DENIED")
    put(child,BUS,rejected="COLO_REQUIRES_RESPONSIBLE_ALLOCATION")
    a=put(guardian,BUS)["allocation_id"]
    b=put(child,BUS)["allocation_id"]
    rpc("relocate_travel_group",{"p_allocation_ids":[a],"p_target_vehicle_id":TARGET,"p_stop_id":STOP},
      rejected="TRAVEL_GROUP_CONFIRMATION_REQUIRED")
    moved=rpc("relocate_travel_group",{"p_allocation_ids":[a,b],"p_target_vehicle_id":TARGET,"p_stop_id":STOP})
    assert moved["count"]==2 and len(moved["allocation_ids"])==2
    query="/rest/v1/operational_allocation_history?"+urllib.parse.urlencode({"select":"*","event_id":"eq."+EVENT})
    def rows(who=token):
        return {r["id"]:r for r in request(key,query,token=who)}
    history=rows()
    assert history[a]["status"]=="RELOCATED" and history[a]["target_vehicle_id"]==TARGET
    active={r["event_passenger_id"]:r for r in history.values() if r["status"]=="ACTIVE"}
    assert set(active)=={guardian,child}
    assert all(r["stop_id"]==STOP and r["vehicle_id"]==TARGET for r in active.values())
    rpc("mark_passenger_desisted",{"p_allocation_id":active[guardian]["id"],"p_reason":"No orphan"},
      rejected="TRAVEL_GROUP_CONFIRMATION_REQUIRED")
    rpc("mark_travel_group_desisted",{"p_allocation_ids":[r["id"] for r in active.values()],"p_reason":"Group"})
    assert not any(r["status"]=="ACTIVE" for r in rows().values())
    a2=put(guardian,BUS)["allocation_id"]
    replacement=rpc("substitute_allocated_passenger",{"p_allocation_id":a2,"p_substitute_passenger_id":sub,"p_stop_id":None})
    history=rows()
    assert history[a2]["status"]=="DESISTED" and history[a2]["replacement_passenger_id"]==sub
    assert history[replacement["allocation_id"]]["replaced_passenger_id"]==guardian
    assert history[replacement["allocation_id"]]["status"]=="ACTIVE"
    # A substitute already on a different bus must transfer with all COLOs.
    a3=put(guardian,TARGET,STOP)["allocation_id"]
    b3=put(child,TARGET,STOP)["allocation_id"]
    outgoing=replacement["allocation_id"]
    transfer={"p_allocation_id":outgoing,"p_substitute_passenger_id":guardian,
              "p_substitute_allocation_ids":[a3],"p_stop_id":None}
    rpc("substitute_with_relocation",transfer,rejected="TRAVEL_GROUP_CONFIRMATION_REQUIRED")
    assert rows()[outgoing]["status"]=="ACTIVE"
    transfer["p_substitute_allocation_ids"]=[a3,b3]
    result=rpc("substitute_with_relocation",transfer)
    history=rows()
    assert result["count"]==2 and history[outgoing]["status"]=="DESISTED"
    assert history[result["allocation_id"]]["replaced_passenger_id"]==sub
    assert history[a3]["status"]=="RELOCATED" and history[b3]["status"]=="RELOCATED"
    assert {r["event_passenger_id"] for r in history.values() if r["status"]=="ACTIVE" and r["vehicle_id"]==BUS}=={guardian,child}
    # E.2.7 local parity: new draft in the same passage, then substitution
    # by a passenger already present, without creating a duplicate allocation.
    active={r["event_passenger_id"]:r for r in history.values() if r["status"]=="ACTIVE"}
    old_child=active[child]["id"]
    guardian_allocation=active[guardian]["id"]
    draft={"p_allocation_id":old_child,"p_name":"New API adult","p_category":"ADULT",
      "p_document_type":None,"p_document_number":None,"p_birth_date":None,
      "p_responsible_passenger_id":None,"p_stop_id":None}
    rpc("substitute_new_passenger",draft,rejected="FINANCIAL_COVERAGE_PENDING")
    assert rows()[old_child]["status"]=="ACTIVE"
    draft.update(p_name="New API child",p_category="COLO",p_document_type="CPF",
      p_document_number="20502",p_birth_date="2026-01-01",p_responsible_passenger_id=guardian)
    rpc("substitute_new_passenger",draft,who=helper_token,rejected="PERMISSION_DENIED")
    created=rpc("substitute_new_passenger",draft)
    history=rows()
    new_child=created["event_passenger_id"]
    new_allocation=created["allocation_id"]
    assert history[old_child]["status"]=="DESISTED"
    assert history[new_allocation]["event_passenger_id"]==new_child
    assert history[new_allocation]["position"]==history[old_child]["position"]
    count_before=len(history)
    result=rpc("substitute_allocated_passenger",{"p_allocation_id":new_allocation,
      "p_substitute_passenger_id":guardian,"p_stop_id":None})
    history=rows()
    assert result["allocation_id"]==guardian_allocation and len(history)==count_before
    assert history[new_allocation]["status"]=="DESISTED"
    assert history[new_allocation]["replacement_passenger_id"]==guardian
    assert history[guardian_allocation]["status"]=="ACTIVE"
    assert len(rows(helper_token))==len(history)
    # F: real API check-in and checkout are operation permissions, not directions.
    outbound={"p_allocation_id":guardian_allocation,"p_trip_direction":"OUTBOUND","p_outcome":"ABSENT","p_confirm_early":False}
    rpc("set_checkin_outcome",outbound)
    inbound=dict(outbound,p_trip_direction="RETURN",p_outcome="ATTENDED",p_confirm_early=True)
    rpc("set_checkin_outcome",inbound)
    check_query="/rest/v1/operational_checkin_records?"+urllib.parse.urlencode({"select":"*","event_id":"eq."+EVENT})
    def check_rows(who=token):
        return request(key,check_query,token=who)
    assert {r["trip_direction"]:r["outcome"] for r in check_rows()}=={"OUTBOUND":"ABSENT","RETURN":"ATTENDED"}
    rpc("revert_checkin",{"p_allocation_id":guardian_allocation,"p_trip_direction":"OUTBOUND"})
    assert {r["trip_direction"]:r["outcome"] for r in check_rows()}=={"RETURN":"ATTENDED"}
    outsider,outsider_token=signup(key,"outsider205@example.test")
    assert not rows(outsider_token), "operational history leaked to nonmember"
    assert not check_rows(outsider_token), "check-in leaked to nonmember"
    departure={"p_vehicle_id":BUS,"p_event_day_id":DAY,"p_departure_minutes":390}
    rpc("set_vehicle_day_departure",departure,who=helper_token,rejected="PERMISSION_DENIED")
    rpc("set_vehicle_day_departure",departure)
    vehicle_query="/rest/v1/vehicles?"+urllib.parse.urlencode({"id":"eq."+BUS,
      "select":"*,vehicle_stops(*),vehicle_day_schedules(*)"})
    schedule=request(key,vehicle_query,token=token)[0]["vehicle_day_schedules"]
    assert schedule==[{"vehicle_id":BUS,"event_day_id":DAY,"departure_minutes":390}],schedule
    assert not request(key,vehicle_query,token=outsider_token)
    rpc("set_vehicle_day_departure",dict(departure,p_departure_minutes=None))
    assert not request(key,vehicle_query,token=token)[0]["vehicle_day_schedules"]
    # Safe audit history is restricted to the coordinator, with no raw payloads.
    audit_query="/rest/v1/event_activity_history?"+urllib.parse.urlencode({"select":"*","event_id":"eq."+EVENT})
    audit=request(key,audit_query,token=token)
    assert audit and all(set(row)=={"id","event_id","action","created_at","actor_name"} for row in audit)
    assert not request(key,audit_query,token=outsider_token)
    assert not request(key,audit_query,token=helper_token)
    print("PASS: authenticated operational API, group lifecycle, RLS denial and history projection")
    # R1: exercise authorization changes without renewing any access token.
    congregation=PREFIX+"000000000003"
    assignment=PREFIX+"000000000008"
    def permission(enabled):
        return rpc("set_access_assignment_permission",{"p_assignment_id":assignment,
            "p_permission":"allocate_passengers","p_is_granted":enabled})
    pickup={"p_allocation_id":guardian_allocation,"p_stop_id":None}
    rpc("update_allocation_stop",pickup,who=helper_token,rejected="PERMISSION_DENIED")
    permission(True)
    assert rpc("update_allocation_stop",pickup,who=helper_token)["success"]
    permission(False)
    rpc("update_allocation_stop",pickup,who=helper_token,rejected="PERMISSION_DENIED")
    assert rows(helper_token), "mandatory helper read access lost after flag revocation"
    # Revoked assignment loses all event access with the original JWT.
    assert rpc("revoke_event_access",{"p_assignment_id":assignment})["success"]
    assert not rows(helper_token) and not check_rows(helper_token)
    rpc("update_allocation_stop",pickup,who=helper_token,rejected="PERMISSION_DENIED")
    # New role, same JWT: only the assigned vehicle may be operated.
    captain=rpc("assign_event_access",{"p_congregation_id":congregation,
      "p_user_id":helper,"p_role":"BUS_CAPTAIN","p_scope_kind":"SPECIFIC_EVENT",
      "p_event_ids":[EVENT],"p_vehicle_ids":[TARGET]})["assignment_id"]
    undo={"p_allocation_id":guardian_allocation,"p_trip_direction":"RETURN"}
    rpc("revert_checkin",undo,who=helper_token,rejected="PERMISSION_DENIED")
    assert rpc("set_access_assignment_vehicles",{"p_assignment_id":captain,
        "p_vehicle_ids":[BUS]})["success"]
    assert rpc("revert_checkin",undo,who=helper_token)["success"]
    # Two independent environments and an event outside the assignment scope.
    other_congregation,other_event,unassigned_event = [
        PREFIX+f"{n:012}" for n in (11,12,13)]
    scopes_fixture=f"""
    INSERT INTO public.congregations(id,name,city,state)
      VALUES ('{other_congregation}','R1 Other','Salvador','BA');
    INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
      VALUES ('{other_congregation}','{outsider}','ADMIN','ACTIVE');
    INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,minimum_paying_age,status,created_by)
      VALUES
      ('{other_event}','{other_congregation}','R1 Other','REGIONAL_CONVENTION','2027-07-10','2027-07-11',10000,6,'OPEN','{outsider}'),
      ('{unassigned_event}','{congregation}','R1 Unassigned','REGIONAL_CONVENTION','2027-07-10','2027-07-11',10000,6,'OPEN','{admin}');
    """
    subprocess.run(["psql",DSN,"-v","ON_ERROR_STOP=1","-q"],
        input=scopes_fixture,text=True,check=True,capture_output=True)
    def has_event(event,who):
        return rpc("has_event_permission",{"p_event_id":event,
            "p_permission":"view_passenger_lists"},who=who)
    assert has_event(EVENT,helper_token) is True
    assert has_event(unassigned_event,helper_token) is False
    assert has_event(other_event,helper_token) is False
    assert has_event(other_event,outsider_token) is True
    assert has_event(EVENT,outsider_token) is False
    assert has_event(other_event,token) is False
    def event_rows(event,who):
        return request(key,"/rest/v1/events?"+urllib.parse.urlencode(
            {"select":"id","id":"eq."+event}),token=who)
    assert not event_rows(other_event,token)
    assert not event_rows(EVENT,outsider_token)
    assert event_rows(other_event,outsider_token)==[{"id":other_event}]
    assert not rows(outsider_token) and rows(token)
    rpc("revert_checkin",undo,who=outsider_token,rejected="PERMISSION_DENIED")
    rpc("patch_event_checkin_settings",{"p_event_id":unassigned_event,
        "p_captain_checkin_enabled":False},who=helper_token,rejected="PERMISSION_DENIED")
    # Promote the same account to coordinator for this event only. Its
    # historical assignment must not bypass a later membership deactivation.
    coordinator=rpc("assign_event_access",{"p_congregation_id":congregation,
        "p_user_id":helper,"p_role":"COORDINATOR","p_scope_kind":"SPECIFIC_EVENT",
        "p_event_ids":[EVENT]})["assignment_id"]
    settings={"p_event_id":EVENT,"p_captain_checkin_enabled":True}
    assert rpc("patch_event_checkin_settings",settings,who=helper_token)["success"]
    assert rpc("list_environment_access_assignments",
        {"p_congregation_id":congregation},who=helper_token)
    # Simulate an administrator deactivating a membership while leaving its
    # assignment intact. Fixture change only, on the loopback database.
    subprocess.run(["psql",DSN,"-v","ON_ERROR_STOP=1","-q"],
      input=f"UPDATE public.congregation_members SET status='INACTIVE' WHERE congregation_id='{congregation}' AND user_id='{helper}';",
      text=True,check=True,capture_output=True)
    assert not rows(helper_token) and not check_rows(helper_token)
    assert has_event(EVENT,helper_token) is False
    assert not event_rows(EVENT,helper_token)
    rpc("revert_checkin",undo,who=helper_token,rejected="PERMISSION_DENIED")
    rpc("patch_event_checkin_settings",settings,who=helper_token,rejected="PERMISSION_DENIED")
    rpc("list_environment_access_assignments",{"p_congregation_id":congregation},
        who=helper_token,rejected="PERMISSION_DENIED")
    assert rows(token), "admin lost access when another membership was disabled"
    print("PASS: R1 live JWT permission grant/revoke, role and vehicle reassignment, membership deactivation and session isolation")



if __name__=="__main__":
    main()
