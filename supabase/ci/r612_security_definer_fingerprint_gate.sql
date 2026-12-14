-- Exact M83 public SECURITY DEFINER identity baseline from Database 151984979201.
-- Additional read-only gate. Does not replace individual source review.
\set ON_ERROR_STOP on
BEGIN READ ONLY;
SET LOCAL statement_timeout='8s';
DO $gate$
DECLARE mismatch_count integer; actual_count integer;
BEGIN
 IF current_database()<>'postgres' OR current_user<>'supabase_admin'
 OR inet_server_addr() IS NOT NULL
 OR (SELECT count(*) FROM supabase_migrations.schema_migrations)<>83
 OR (SELECT max(version) FROM supabase_migrations.schema_migrations)<>'20261213005021'
 OR to_regnamespace('sct_session_private') IS NOT NULL
 THEN RAISE EXCEPTION 'R612_FINGERPRINT_CONTEXT_DRIFT'; END IF;
 WITH expected(identity,definition_sha256,service_execute) AS (
   VALUES
      ('public.accept_environment_invitation(p_invitation_id uuid, p_token text)', '1af387337d0895e870730d13a356cc3be1ce46bf25f3c2bc1b2885652e364bea', true),
      ('public.add_colo_passenger(p_passage_id uuid, p_name text, p_document_type text, p_document_number text, p_birth_date date, p_responsible_passenger_id uuid, p_day_ids uuid[])', 'ecb5ec4e97a6f2f4b27f7b51bc83132b95697f0a799e9976e32ce8477d818357', true),
      ('public.allocate_passenger_for_day(p_passenger_id uuid, p_event_day_id uuid, p_vehicle_id uuid, p_stop_id uuid)', 'e7f85d217daf1bbe833d40530c5101e3e5842e888d8189b050d8addcbd83a0c2', true),
      ('public.archive_transport_event(p_event_id uuid)', '18cef43c2ed39b28e7d26248196d4fc00c3963a6f9dfbcc224ca7c3a028f8af5', true),
      ('public.assign_event_access(p_congregation_id uuid, p_user_id uuid, p_role invitation_role, p_scope_kind text, p_event_ids uuid[], p_permissions jsonb, p_vehicle_ids uuid[], p_check_in_authorized boolean, p_check_out_authorized boolean)', 'e3d435088a689375264a2951c60a0fee0dc5d670639f9c3dc27750bb42c683a8', true),
      ('public.assign_vehicle_staff(p_event_id uuid, p_vehicle_id uuid, p_captain_user_id uuid, p_helper_user_id uuid, p_captain_person_id uuid, p_helper_person_id uuid)', 'fa861ac353df81684edd9e81df671578013d80d801b0bc36a1e300b850c49aeb', true),
      ('public.begin_notification_device_proof(p_congregation_id uuid, p_generation bigint, p_revision bigint, p_platform text, p_token text)', '621e3638cced645f0afdb487c85b6c7ebfd931e18175d59d11e276713cee1424', false),
      ('public.can_access_receipt_storage_path(p_object_name text, p_action text)', '59f472890ae557a02e760ec0b5f41122e4181ae37a4ff95542adaa129ce1c2da', true),
      ('public.can_manage_congregation_people(p_congregation_id uuid)', '9d77239c61cec6cbfcd479b33e16cca52664bd074987787587e7787a65555d7b', true),
      ('public.can_operate_vehicle_check(p_event_id uuid, p_vehicle_id uuid, p_operation text)', 'ebc40f9491b5146a7f19c9ceef57964eb57b590628821735f005807c99f640de', true),
      ('public.can_view_person(p_person_id uuid, p_congregation_id uuid)', 'b131dc54b5998eaa6d5d939aac189762f35c9ec673b4d771f4b5e092ec8f2d0d', true),
      ('public.clear_notification_device_context(p_congregation_id uuid)', 'e1d28f520c938b9223450365f2cc41a87487cfb85500c9388accc0a8ba3e3074', false),
      ('public.clear_secure_notification_device_context(p_congregation_id uuid, p_generation bigint, p_revision bigint)', '34a2e2fe0655799e3dc5479887a719c27c1073128304727f0b531dfd4ab36590', false),
      ('public.close_notification_device_session()', 'bdb7f155a21d1a163272fa4431c108b78cd69e0e8e7e63ce82bcc5ea8be9bd30', false),
      ('public.complete_notification_device_proof(p_congregation_id uuid, p_generation bigint, p_revision bigint, p_challenge_id uuid, p_nonce text)', '4edf6bdba0b0581269d537d57e9648704ea063afb428a3276fcd57e92bb75de0', false),
      ('public.create_environment_invitation(p_email text, p_congregation_id uuid, p_expires_in_days integer, p_event_id uuid)', 'cdb4f81bf4e6674b8559b1ce603f1ded7cbada84e056de5f97eedf41401decf4', true),
      ('public.create_passage_group(p_event_id uuid, p_buyer_name text, p_paid_cents integer, p_payment_method payment_method, p_passengers jsonb, p_notes text, p_confirm_bypass boolean)', '661b8ee9331ae4f70b78d621219ca653623ce7ba54be5c1fa4f9783b49eff771', true),
      ('public.create_passage_group_detailed(p_event_id uuid, p_buyer_name text, p_paid_cents integer, p_payment_method payment_method, p_passengers jsonb, p_notes text, p_confirm_bypass boolean, p_registration_date date, p_payment_date date, p_payer_person_id uuid, p_payer_name_snapshot text)', '2d6ba9fccc60050df06f3ce5026e3f084af24ccb753b8319cad67d97f0f87358', true),
      ('public.create_sct_environment(p_name text, p_city text, p_state text, p_code text, p_country_code text)', '74c42110c1fe5b5ed543c8038b72052740e3569e965704dc410d2befca81f0d4', true),
      ('public.create_transport_event(p_theme text, p_type event_type, p_start_date date, p_end_date date, p_daily_fare_cents integer, p_minimum_paying_age integer, p_passage_deadline timestamp with time zone, p_preliminary_list_deadline timestamp with time zone, p_final_list_deadline timestamp with time zone, p_congregation_id uuid)', 'b47d80806e4bc40d9cdc910ccd8902ee359f262c5294e89d20042e15edf027fe', true),
      ('public.current_auth_email()', 'f657624e79c9a86e5f3ac1b8893bcd10a61fd4e5320716da69b2e4aab2a48fa5', true),
      ('public.delete_passage(p_passage_id uuid)', '90861fce06718b397be3d0345989fac2b8c92f3ad0318b17bac99e0967f80ac3', true),
      ('public.ensure_profile_exists()', 'a2c69bbe9c7733670a05705bc39c7779c981a86d4ee68428cac964cb40cca6fc', true),
      ('public.get_event_deletion_impact(p_event_id uuid)', '6617ce79aea724a2b1154683c7fea44026d346fee8b7a5b82b65a1fc82c63ecf', true),
      ('public.get_event_team_details(p_event_id uuid)', '7fbd5d81ce687ed24cb04f06413fdb0c26a9fae7fb91ec0df88ff02ac50d7d7f', true),
      ('public.get_my_congregations()', '277c3a38eaf41b5d169a86fa414b9992909b3d0f592851ac260fa1f0ec3a668d', true),
      ('public.get_my_pending_invitations()', '7ead6a8d8c47b39e25dd113dc8e4c8b2edc4d38a3487827bddf51f563bde3583', true),
      ('public.has_active_access_assignments(p_congregation_id uuid)', '63adbc5c2aacf4b26957ca3f374d7ac020ce62dc4adfc5d9aba70db5e9e9b7a0', true),
      ('public.has_entered_access_assignment_model(p_congregation_id uuid)', '4fb4d61ba9ead57564075b2bcaa04fca20535028a8e93eb11a87bfcc63efde90', true),
      ('public.has_event_permission(p_event_id uuid, p_permission text)', 'c7604f8c8291017d62100bc885b5a28968972f96015047ea5357f7964f90f910', true),
      ('public.is_assigned_captain(p_event_id uuid, p_vehicle_id uuid)', '685d4fd01d4c57a145fdfa419efbe3a79aa8bf5a0186b440e579f646a94b5e1d', true),
      ('public.is_congregation_member(p_congregation_id uuid)', '4e947cba76aad77930535676127813ac97797a587b06366c25d68d6d379339af', true),
      ('public.is_environment_admin(p_congregation_id uuid)', '5fa4720bef0e457034d88906fe59dce3b95b8e37926fe7806009b56e77d0c2e0', true),
      ('public.is_event_coordinator(p_event_id uuid)', 'c8ea0c29d8190ef88dbbb219f2c1aebae83328f80c936d94a3ba87674dacf4ab', true),
      ('public.is_event_member(p_event_id uuid)', '46afd5b386d72f87c75593a0c6c081c8c16565f7d4e8dbf0c682e249d3984735', true),
      ('public.list_environment_access_assignments(p_congregation_id uuid)', '40889cfcf2ea4bfc1b92a9c81d240bcb9375a999d57cca20619fd17b15d7b577', true),
      ('public.list_environment_event_summaries(p_congregation_id uuid, p_include_archived boolean)', '74c2eda03d3dd11b3c92d7987265c4afc4fb81a6c864aadbee9ef0f4ceff9088', true),
      ('public.list_environment_invitations(p_congregation_id uuid)', 'fbdff4891ba46aea67838e687f687f7bd3e7daf254b17b0642d4473d265010b2', true),
      ('public.list_environment_members(p_congregation_id uuid)', 'be288af5f30f9204c3294c61e9920be2e81d8bdc4ebedabd28b5ee4ac4c7d744', true),
      ('public.list_environment_vehicle_summaries(p_congregation_id uuid, p_event_id uuid)', 'a0acfa551b4d2c4c46c204fbb72609bf56a8c3bf7351979b755453c82642ae19', true),
      ('public.mark_all_notifications_read(p_congregation_id uuid, p_through timestamp with time zone)', '15a3f04aea66f5a1f88a900849ff2f3b558f54df121f7167f9d9e5eade9f4b39', false),
      ('public.mark_notification_read(p_congregation_id uuid, p_notification_id uuid)', '67f6594b3bd3e806610a01f76cd621b00e6a4037b6f7c1da07b8328f5b3e2b09', false),
      ('public.mark_passenger_desisted(p_allocation_id uuid, p_reason text)', '3b5bc4268d7313cedf611f37a05c7823e024f8d2ba1fb5575ac6bc32c0bf846a', true),
      ('public.mark_travel_group_desisted(p_allocation_ids uuid[], p_reason text)', 'a65124c186ede5a6b3a562be56e09a5630e54beb748b2f51343763233c7f8ae1', true),
      ('public.notification_device_context_status()', '207706c441758d22aab4e6d5915b30031674fba2ee6036d010412dc1d205b58d', false),
      ('public.open_notification_device_context(p_congregation_id uuid)', '1e32b24b78552cc02b5a0e5796a2f061955c30ec49f5c86c6b3804ad57f58c42', false),
      ('public.patch_event_checkin_settings(p_event_id uuid, p_captain_checkin_enabled boolean, p_helper_checkin_enabled boolean)', 'b3b6b67c0a40093591ded83c9be16ca7a6ba73844315b255c76397aab7de7f8b', true),
      ('public.peek_environment_invitation(p_invitation_id uuid, p_token text)', '6ab0c6da3ee5e1f8c179a8254c90efbb3beef5ed7d5c7393328215519cbdffc3', true),
      ('public.perform_checkin(p_allocation_id uuid, p_trip_direction trip_direction, p_confirm_early boolean)', 'f86d8c4fdecb7efef04df590175ab3956ae491b3cc5b6a149755ea3673ea0ea2', true),
      ('public.reconcile_payment_allocations(p_payment_id uuid, p_allocations jsonb)', 'e3fd5db33dea5e55320bb16c79b6e7f7c74edd089150c8d5f0e5fa093cdb6d7a', true),
      ('public.record_payment(p_passage_id uuid, p_amount_cents integer, p_payment_method payment_method, p_notes text, p_payment_date date, p_payer_person_id uuid, p_payer_name_snapshot text, p_allocations_known boolean, p_allocations jsonb)', 'b02dfdc72b478f16583fc90f9c3d5e3850e45de0d24792ed2b6712107a7ee78d', true),
      ('public.register_notification_device(p_congregation_id uuid, p_generation bigint, p_revision bigint, p_platform text, p_token text)', '4ad07c63fb92627bf3d6b4f8a0e5b3b17525097dd914afc91164615d508d1adc', false),
      ('public.relocate_travel_group(p_allocation_ids uuid[], p_target_vehicle_id uuid, p_stop_id uuid)', '6d2f3c42eedfc0bf42104b6ecf033f3354312a33a30c062d9095a726be38612b', true),
      ('public.remove_event_staff(p_event_id uuid, p_user_id uuid)', '6308f428eecc8cd9d59a4c58c9b92c2b9b3d874c2184a90fd5af4170429f6098', true),
      ('public.remove_passenger_from_passage(p_passage_id uuid, p_passenger_id uuid)', '81a4317cdf595dc4af69846808c98561c4ed74e0f98841110ee87e8532619c6d', true),
      ('public.replace_passenger_days(p_event_passenger_id uuid, p_day_ids uuid[])', '52044103e4fa6508225853d39065472bbf361eddc1d0802e4174aa070050e332', true),
      ('public.revert_checkin(p_allocation_id uuid, p_trip_direction trip_direction)', '4aa670ee0bfaa8059d394009dbfb20a07bb0b40d9ade5dd4d7369bdbcc90fe8a', true),
      ('public.revoke_environment_invitation(p_invitation_id uuid)', '8761dd45a6ec79eecb42234aa237cc9c65523e32d0ce392e0f2662d0d0adbd39', true),
      ('public.revoke_event_access(p_assignment_id uuid)', '311cf2a8a8400f5282b300cf0bf852c77f48cc86367220f6422d54d028285095', true),
      ('public.rotate_environment_invitation_token(p_invitation_id uuid)', '28d36d3f1954516b31711cc4cdda7d5799a4dc7ed506fafc49e04b0751d7d584', true),
      ('public.select_secure_notification_device_context(p_congregation_id uuid, p_generation bigint, p_revision bigint)', '7763a9d9391a3acc04eb6840b17bc2f287be7bc23e9a82e4deed856e652a2832', false),
      ('public.set_access_assignment_permission(p_assignment_id uuid, p_permission text, p_is_granted boolean)', '633769568374c80c015eca216b96351c2be78f1b3314ed5d930de924fdfe262f', true),
      ('public.set_access_assignment_vehicles(p_assignment_id uuid, p_vehicle_ids uuid[])', 'd96a377964dc3603b157200932e8ee79109f2961b6072489f9fd344ac66c365a', true),
      ('public.set_captain_helper_check_flags(p_assignment_id uuid, p_check_in_authorized boolean, p_check_out_authorized boolean)', '7ddcd6b8f684837961595cd3245be259041a6a9275cbac8f6ae708c3008f746e', true),
      ('public.set_checkin_outcome(p_allocation_id uuid, p_trip_direction trip_direction, p_outcome check_in_outcome, p_confirm_early boolean)', '5481edef6638eb07156fb22cc980479416e2f3c045b742f08da54bee7a6b7d88', true),
      ('public.set_notification_device_consent(p_congregation_id uuid, p_generation bigint, p_revision bigint, p_granted boolean)', '7d5a655bc4971b9cd43e4971804dc858982cb7cda4c4aec52381fbe651aeb41a', false),
      ('public.set_vehicle_day_departure(p_vehicle_id uuid, p_event_day_id uuid, p_departure_minutes integer)', 'a8ff9b30c12ea255622b2e365f1a6cfea95f393696bfb53c026e5e9b5e9a4601', true),
      ('public.substitute_allocated_passenger(p_allocation_id uuid, p_substitute_passenger_id uuid, p_stop_id uuid)', 'e10a61f234f32cd8c718eaa4a3ef12732c29cbf8137cf6ee7b50b995341fd45d', true),
      ('public.substitute_new_passenger(p_allocation_id uuid, p_name text, p_category passenger_category, p_document_type text, p_document_number text, p_birth_date date, p_responsible_passenger_id uuid, p_stop_id uuid)', 'b97b016ff12f25f76f1cfb2b11c07b357806c51b2e33b47b0debcc427f5ded46', true),
      ('public.substitute_with_relocation(p_allocation_id uuid, p_substitute_passenger_id uuid, p_substitute_allocation_ids uuid[], p_stop_id uuid)', '1ad835c74ec0a2b8bd7599f19941d44dd53c328dce4bcc4e5df2f5b8a005342c', true),
      ('public.unregister_notification_device(p_congregation_id uuid, p_generation bigint, p_revision bigint)', 'd6490f7d6f740a77b1d08702bdf196c836ec1eb9231a573f1f7950c5896b9e1f', false),
      ('public.update_allocation_stop(p_allocation_id uuid, p_stop_id uuid)', '75a29155085cb1d7e3fd867d34951a064392f3049ad82b0d38733281e06548e2', true),
      ('public.update_passage_group(p_passage_id uuid, p_event_id uuid, p_buyer_name text, p_payment_method payment_method, p_passengers jsonb)', 'a2378a8fd7bbf0ca5af2c2299c4e4ac7db7eb0f507af2285ff2f7987181f67e4', true),
      ('public.update_staff_permissions(p_event_id uuid, p_user_id uuid, p_permissions jsonb)', 'b45f4ee02869c37d03576ba676b647ab12e4c395fabfdf40119997f0a7344e58', true),
      ('public.update_transport_event(p_event_id uuid, p_theme text, p_type event_type, p_start_date date, p_end_date date, p_daily_fare_cents integer, p_minimum_paying_age integer, p_passage_deadline timestamp with time zone, p_preliminary_list_deadline timestamp with time zone, p_final_list_deadline timestamp with time zone, p_captain_checkin_enabled boolean, p_helper_checkin_enabled boolean, p_status event_status)', '3575972cd2f49e9675332e5b73ca1234c95dde4a41f11f9faeb08e393d242d79', true),
      ('public.upsert_vehicle_with_stops(p_vehicle_id uuid, p_event_id uuid, p_name text, p_type vehicle_type, p_physical_capacity integer, p_local_capacity integer, p_stops jsonb, p_reassign_stops jsonb)', '91bc7978e411e3cfc1af96068d258547084ab2fa257ec702bdbca33c4eb8702b', true),
      ('public.void_payment(p_payment_id uuid, p_reason text)', 'c119a3dbb498e4cc2cba5b80010a8855e192dfef7ba471445ff5e8bee4208853', true)
 ), actual AS (
   SELECT format('%I.%I(%s)',n.nspname,p.proname,pg_get_function_identity_arguments(p.oid)) AS identity,
     encode(sha256(convert_to(pg_get_functiondef(p.oid),'UTF8')),'hex') AS definition_sha256,
     has_function_privilege('service_role',p.oid,'EXECUTE') AS service_execute
   FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
   WHERE n.nspname='public' AND p.prosecdef
     AND has_function_privilege('authenticated',p.oid,'EXECUTE')
 ), differences AS (
   (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
   UNION ALL
   (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
 )
 SELECT (SELECT count(*) FROM differences),(SELECT count(*) FROM actual)
 INTO mismatch_count,actual_count;
 IF mismatch_count<>0 OR actual_count<>77
 THEN RAISE EXCEPTION 'R612_FINGERPRINT_BASELINE_DRIFT count=% differences=%',actual_count,mismatch_count; END IF;
 RAISE NOTICE 'R612_FINGERPRINT_BASELINE exact=77 differences=0 service_acl_exact=true';
END;
$gate$;
ROLLBACK;
