# R6.1 — Infra inventory / audit (Supabase São Paulo prep)

Date: 2026-12-13. Branch: `sct/r5-integrated` only. Status: **documentary inventory complete**; **hosted project unread** (auth declined / no CLI token).

Companion living tracker: [r6-tracker.md](r6-tracker.md). R5 closeout: [r58-integrated-homologation.md](r58-integrated-homologation.md).

## 1. Authority and ancestry

| Item | Result |
|------|--------|
| Mission | R6.1→R6.12 authorized on `sct/r5-integrated` only |
| Checkout HEAD | `afdb389c5d15a3463e000f5277c9e94eaec3f097` |
| R5 functional evidence ancestor | `290f065203d1f164b60313da500661ab137e96bd` → **yes** |
| R5 docs tip ancestor | `afdb389…` → **yes** (current tip) |
| Freeze `92123da` | ancestor **yes** |
| Beta `9a165e0` | ancestor **yes** |
| Docs tip CI | **11/11** check runs success (GitHub Checks) |
| New branches / merge / force-push | **none** |

## 2. What this stage is / is not

**Is:** inventory of local stack, migrations, workflows, documented hosted target, custody gaps, and stage gates for R6.2+.

**Is not:** remote Dashboard inspection, `db push`, Auth/Storage/Realtime mutate, paid upgrade, R7 start, Push enablement, or claim that São Paulo is empty/configured.

## 3. Documented hosted target (unverified this run)

From [deployment.md](deployment.md) / [auth-etapa-a-setup.md](auth-etapa-a-setup.md) / [staging-checklist.md](staging-checklist.md):

| Field | Documented value |
|-------|------------------|
| Name | Sistema Coordenado de Transporte (SP) |
| Org | Nestor Solutions |
| Region | `sa-east-1` |
| Plan | Free (no add-ons) |
| Project ref | placeholder `<PROJECT_REF>` only in repo |
| Schema (last written claim) | intentionally empty pending authorized apply |
| Receipts bucket | not created remotely (migration versions local `payment-receipts`) |
| Legacy | Ohio project exists historically; **do not mutate** |

### Hosted access attempt (2026-12-13)

| Channel | Result |
|---------|--------|
| Supabase MCP | Auth prompt shown; **declined by Nestor** |
| `npx supabase projects list` | `AccessTokenRequiredError` (no login / token) |
| Cursor app secrets | empty for this workspace |
| `supabase/.temp/` | only `cli-latest` — **not linked** |
| Agent Docker | unavailable — no local `supabase start` here |

**Blocker ID R6-HOST-AUTH:** cannot confirm project ID, plan, region, schema, Auth, Storage, Realtime, or backups until safe custody + authorized access. Do not invent credentials. Do not claim remote homologation.

## 4. Local stack inventory

| Component | Value |
|-----------|-------|
| `supabase/config.toml` `project_id` | `Projeto_Nestor` (local distinguish name) |
| Postgres major | **17** (`[db].major_version`) |
| API max_rows | 1000 |
| Storage file_size_limit (local config) | 50MiB (bucket migration caps receipts at 10MiB) |
| Auth site_url (local) | `http://127.0.0.1:3000` |
| Auth signup | enabled locally; anonymous **false** |
| Auth min password (local) | 6 (Dashboard checklist asks ≥8–10 for hosted) |
| Realtime | enabled locally |
| Seed | `./seed.sql` enabled on reset |
| CLI in agent | 3.6.0 available via npx; **CI pins 3.2.0** |
| CI stack | disposable PG17 + Auth + Storage + PostgREST + Kong (Studio/edge/etc. excluded in Database workflow) |

## 5. Migrations ledger (83 — preserve byte-for-byte)

Count on tip: **83**. Aggregate SHA-256 of ordered per-file SHA-256 digests: `8343dfad6827dd6666eab823463e9c6172b4393614eb379e294053fb6e9bf3ef`. Aggregate of ordered git blob IDs: `3286309c310caf8b21a9100c635d59bd549aa40551e60dc66cb812f334fe79b2`.

Known R5 tip hashes retained (matches prior J12 acceptance notes):

| File | Role | sha256 |
|------|------|--------|
| `…_r53_contextual_colo_seat_occupancy.sql` | M79 | `afb2d66e212e311d386f21b21bcec2ed25b08ea353e7690d98b491eef25dda94` |
| `…_r54_financial_identity_sets.sql` | M82 | `16ed9b5adf72e2f7c13c5baf50533229b295490e19d5584118a5a1c771222922` |
| `…_r54_legacy_summary_lateral.sql` | M83 | `7a335834a3e34a7a74795d8b985c8093440d40f4cad393dc96d83c91588b5256` |

Beta Push fail-closed migrations present: `20261211013000`, `20261211020000`, `20261211023000`. Receipts bucket migration: `20261204160000_private_receipt_bucket.sql` (`payment-receipts`, private, 10MiB).

Full per-file table:

| # | Migration | bytes | sha256 | git blob |
|---:|---|---:|---|---|
| 1 | `20261009160000_initial_schema.sql` | 53575 | `23d3bcf3a3f05af6e435bda37e25acac0f72f7cd540784282f08582fc9483ce6` | `45a8cf6f3101df534f3479edd2468c23d3447089` |
| 2 | `20261013160000_phase1_auth_invitations.sql` | 19918 | `f7e3a07366b9c831e0a8cfeb85b7ea9a848a550bd78e2a281072aabed332f417` | `a1c1a9b2f9a5558be9f5bf158b4ee808dd8bc8fa` |
| 3 | `20261110000000_stops_and_captain_restrictions.sql` | 75254 | `0ca08a5baa8fa1c991329872c7752de926c77fea7a43cb6d688830e41bced508` | `8dd33b5672b7b79944a757379b0af8bc1d8fe7dc` |
| 4 | `20261129000000_create_sct_environment.sql` | 4708 | `dd7ca26f25c41e1d1d56fb39f1dcb0242034a2d9410f54e1d1db83fe067bc3cd` | `ea1e9b0dc5fbcd966d247ddddb389bddf9f74b9d` |
| 5 | `20261129120000_environment_invitations_etapa_b.sql` | 18928 | `b7486d6d9ec7124072208b9eaf921bae41f7ef3686b2c4cc4b5c8fb37cc5e933` | `11181724c4c7ee89c327bf96e5abeeaa883be9ce` |
| 6 | `20261129200000_authorization_etapa_c.sql` | 36072 | `288cf5c0bd2adedb06360ebb38805f51c63b6db943f7cd54a8ffef124e9eb5e4` | `d3023472a12807af7fa0ee48071a59e58d427c3f` |
| 7 | `20261129230000_vehicle_check_authorization_etapa_d.sql` | 18078 | `79440555f72993b27ace3d749bf586bf756be39056bf6a7fbb306f87585b6f8e` | `0dde1234c6e64ea555f1a3f351d4f5cbe1ac36e0` |
| 8 | `20261130010000_authorization_hydration_etapa_e.sql` | 8712 | `95152586abdb02aa5309eec3f8284f39449590ff4ff016c992af9da6d2f323e7` | `4dfcc10251665a904cfdc35355900ec6e11a9e0e` |
| 9 | `20261130120000_trip_check_operation_etapa_f.sql` | 7229 | `cbf6b0db179a38f173533717041f8700ca252c74618a159429732c76ba6c84c9` | `aad86e9b92eec6259e08d35922b63bf61125a7b3` |
| 10 | `20261130130000_event_staff_no_additive_privileges_etapa_f.sql` | 9396 | `20a5056cf64fc3aa3262e56412a47cfde242e88bf1a6ba1d82f407e565cf1bd4` | `36c9fa11521f44a7041037fe3b0f7247698d543e` |
| 11 | `20261130140000_access_assignment_model_marker_etapa_f.sql` | 10529 | `c06c61299455b510689a002e5ca5422e2f876facac47db200c0630ff1d706d06` | `b32f2a6db08d3b094daf81cd9f9690781cc424c3` |
| 12 | `20261130150000_access_assignment_history_durability_etapa_f.sql` | 3957 | `43537eaab0facca6060e1d60b4eccd9095f7aadb129d76c5f91c7e4dc771d517` | `e97feb9e9961f712cf70bb8e464cb42c20af1ebd` |
| 13 | `20261130160000_secure_assignment_delete_guard_etapa_f.sql` | 10703 | `f64b404b62bbc21d47009eef01a16ee32eaf8745d134fc65cabab89ce02c7a33` | `f3dbf23c4aeb43949e22586de886e9944fe43210` |
| 14 | `20261130170000_security_definer_search_path_audit_etapa_f.sql` | 21992 | `bf59c49c1616de465b81710a30e8cc2f13899984b37c4bffec1a44dd19cb8ddf` | `250d84a56880bca9b0e91d30953117c5503463e9` |
| 15 | `20261130180000_security_definer_empty_search_path_pg_temp_etapa_f.sql` | 13046 | `41344bcb1d6344c135448cd643d0f7edd858c8c58d789c1ccfd7d653fe17fb3a` | `26809f727859a059feb06f0a05be2ce9e72d8f7b` |
| 16 | `20261201120000_fase1_enum_colo_and_checkin_outcome.sql` | 2185 | `a64134d096c7b6de14d4b7989f16212b6a19077813d3a29359e4e997cb6381b5` | `8c963c8900486d863d2bd1f24aa6441fc5b4ba15` |
| 17 | `20261201120100_fase1_security_rls_views_rpcs.sql` | 130314 | `9851e152713901b4a15ad9b88c58b6fd02ed1c158e48112f52f8b885e02a6ca1` | `1e8368a81dd0b956896f25142f01539a953401ab` |
| 18 | `20261201120200_fase1_2_pre_homologation_fixes.sql` | 10609 | `d57b270573ff7f7d03e19c58f951c4a76593529f8c1e5f1d3de255fcbfd09a6d` | `48381ae4131ac3d4bc407824d3ed37d3e47d383b` |
| 19 | `20261202130000_revoke_invitation_empty_search_path.sql` | 2294 | `b20e33a1b2d34951479dcd8c0cd26ea1d432c5a9cac14ecff629f67911f5fd61` | `0e80ea29a6cf0494647f469f5d4babee9cec6524` |
| 20 | `20261202140000_bind_invitation_identity_to_auth_email.sql` | 7854 | `16788c19ad7e1839691972115d51f20d2201dd1a200ff297d9c5f4996672a478` | `6ae362a76ea6e6ad6e9ed3d7f2705620154f2b24` |
| 21 | `20261203120000_colo_responsible_and_passenger_delete_guards.sql` | 37133 | `cb5aab6d621f2b0b3e2aed5b74d5098875bd13029134038e36c6b6fa906438ca` | `6cd98dcb48ab7b7796e925aee217fda77b934dcd` |
| 22 | `20261203130000_align_passenger_days_and_desist_rpcs.sql` | 19558 | `68e4294304c7551ee9e203b5940cb1f4fcc5182a631d9e034bbfb86edddf76b7` | `7d435c1a4a6be667de83307b5e0862d773902e70` |
| 23 | `20261203140000_guard_update_passage_financial_integrity.sql` | 23326 | `e96f84c6a3eb965c41dbfd125b57032f79981edcbf96c07a2ecef894302367c4` | `6c6ee3f9b62eca5c8b6b4902762024ff2db38b00` |
| 24 | `20261203150000_add_colo_passenger_rpc.sql` | 15260 | `f7008915cd622740bb2da22eff73b2441d20634dad43967412067a410c3e6994` | `2d469b36948be0c6e863f31cf9859b13dac15237` |
| 25 | `20261203160000_remove_passenger_from_passage_rpc.sql` | 13990 | `a1d26d389005aa9e0d34a7c4a579612b4e3844944eaa6a8baa2e805407397431` | `c61d483ea75def4a149b5b1b940c4875d33b1bea` |
| 26 | `20261203170000_delete_passage_rpc_and_financial_delete_hardening.sql` | 15752 | `9639f769d7bfb0f93e394ae7e58e154fab104e528873c1b67d12cce90c70f90e` | `4e4d069ce77c7b36a20130478764e2fb834d0bfa` |
| 27 | `20261203180000_event_archive_hardening_and_delete_guard.sql` | 14987 | `cc993f0d8fc01a64eb22eeb028ee0468483d192ba2b0d73196c5f83fa1607977` | `8fad24eb4e7bba20a7566fbc7d4234b39adab009` |
| 28 | `20261203190000_vehicle_security_hardening_and_delete_guard.sql` | 27113 | `37a324495c4384380a5a8d9e29650ce3d5bf1051bd087f7e903fd54c63bce2ad` | `45d8b779f16553c8bebbb49f289b2f8cb243ee16` |
| 29 | `20261203200000_assign_vehicle_staff_hardening.sql` | 11959 | `581db3635df76b56fc3a51c777e1a055dbf7a2062c2a69af4a4a2457f358ef6f` | `3f87da6e5964f7d3ea6db75e854aee12da128564` |
| 30 | `20261203210000_passengers_and_people_security_hardening.sql` | 8244 | `450283db39552f14b6295eb95e01913b5ade8a60f6e0f9d29d3bdb8ffe625a5f` | `6c32db45585b3d65bb29660ed50353c58edc0095` |
| 31 | `20261203220000_allocations_security_hardening.sql` | 38262 | `3157050dd6a2f9513c12cc808198950eb35fd2faccd901458b7a5aa52ed66a67` | `6bb15f65ba28b152a803412649e50f6e98ef51ac` |
| 32 | `20261203230000_payment_allocations_schema_and_hardening.sql` | 46629 | `f7bef2d820404366a8c0690e026f7a094898a4423fd39a46641e10c95719cc9e` | `06391f37949b0b4416722a940f4e10c4d5d05e3d` |
| 33 | `20261204000000_financial_allocations_rpcs_e1b31.sql` | 53677 | `61085f995412b5a6f1435a2420fcbd77fed5bab468cffdf5cbb47a48627fe4a0` | `1ed32e2e9d3ba1ef02af1a37e6800988eed115b9` |
| 34 | `20261204010000_compound_passage_event_integrity.sql` | 64274 | `2e01a6d3a84d3240c427461a18dcb2ab931a965710c8489f3c6286ef3c2892c8` | `9854b58637caf24136e9ef852c895fc871835f4c` |
| 35 | `20261204020000_allocation_financial_gate.sql` | 22580 | `4a5ce881567d8a72eee1984754a1fbfc8e197f89664629cd9dd95cbf699c9f62` | `b0e82aa68fe74530439bb7564faafe7638dbb237` |
| 36 | `20261204030000_preserve_allocation_financial_coverage.sql` | 5492 | `652c9eee1c0792c4ba7131eb6cea195e86919a2e6f76cdb4a848a213b4572936` | `20ea80fc8f2da6a8a4d6883486efce296201231d` |
| 37 | `20261204040000_detailed_passage_financial_metadata.sql` | 16591 | `3f92cfec1b3f93bf600c625ae613383df60d3fc740e17d6db063a7807bcaaba9` | `dfe1756330f18c25d0e335804a4858ca63fac4ab` |
| 38 | `20261204050000_operational_allocation_context_integrity.sql` | 15978 | `827789bb8ff09059f7515f402dc493278a1d980e5bac2a19ac1ab44472ea7393` | `9b8e578e692e320e15bcc133d97543a052277d03` |
| 39 | `20261204060000_atomic_travel_group_operations.sql` | 17295 | `5d7fe458a4ddce7a02bc462a3e8652a0f84e7c3d8f1fcc6c9639e346dfa897c7` | `f8b951ecb2acd5a093ddd5f2224e31855de8d72e` |
| 40 | `20261204070000_allocation_substitution_history.sql` | 3705 | `f523628c450cfe1d42866dceb23d3586162418b7f9b4cde8b4285f3b2960ac31` | `9ae1c7ba254a4ab311b6e80563bdd53dbe6d28d2` |
| 41 | `20261204080000_canonical_pickup_permission.sql` | 3832 | `126367832a9b059ef485e787b4105eb78bb7d81ac7c7dca44bcefecc1597e35c` | `e9bb41e25aad02927e7ffa47288f709b04ba910d` |
| 42 | `20261204090000_stale_travel_group_guard.sql` | 4746 | `a652287bb911e8392534759867d054e8e452979f13cfe1b91ad0cfbf37c1668b` | `72e4c8948b9d15a434e3966b9d48df307517699b` |
| 43 | `20261204100000_operational_history_and_checkin_locks.sql` | 11048 | `dd167bd837a49a9078821bd457986f25ca4f47a9d4084c8a240965b2f23884fe` | `f657e25d55c11aa16d5fa1c59124e9b016b6f24a` |
| 44 | `20261204110000_atomic_substitute_transfer.sql` | 4335 | `08f5665c2abdc1891497cd422c25e4dc89a367fb6e21ae3c1b35d11a001e11e7` | `3dad87979f9d0be0ad37c600c6069e531f26d39c` |
| 45 | `20261204120000_local_substitution_parity.sql` | 14273 | `c9d5fc139b7224bdc6ebdb15543b9e53d3d34c4fe798d24ab752cb72fd9a0d5c` | `c713c1fa727072ced07e58c3d829200f24975375` |
| 46 | `20261204130000_validate_existing_substitute_context.sql` | 5053 | `d4175d95a98e7a6f2273eb973741e42802fbed14d2418828bd79df377cbf7042` | `323a843c83eeb0d416e2230d541d2124beaea7e5` |
| 47 | `20261204140000_vehicle_day_departure.sql` | 4641 | `23a8bab8922f5b0fe6881cb9250106e49cae79e4b7dc5e1b4b8dba4e3d0c580b` | `311de080ba6ef20d27f8ffc55ded3641e8f3bebd` |
| 48 | `20261204150000_remote_checkin_projection.sql` | 6586 | `55e7ad9ef674ee93b926d802159ac4e1ca0a759f822cae895ad06247ab5d243d` | `05e035e01e8a2a943d0b76f1d81e2a68117027ad` |
| 49 | `20261204160000_private_receipt_bucket.sql` | 3061 | `09548acb15b3f65f867e0c534b503f264dfd752671bf218ffae4765a2a1b9265` | `e28b60226659c47f37b5cd77964000dcae22d8de` |
| 50 | `20261204170000_patch_event_checkin_settings.sql` | 2362 | `9d2545842d55b730cd69a25a04620a40a8e3dbfc6a2a62dbf113a04205b25bd3` | `9d1f3a6f94d809229a9d5e7212c29a3d92d94cfe` |
| 51 | `20261204180000_safe_activity_history.sql` | 701 | `3a5606ceea16fd86311056944666d4c128914b1e0ccb5734fda9ee3acc373f3f` | `dcdb9779964fa24f5ed753dd6d18acff6bb486c5` |
| 52 | `20261204190000_r1_active_membership_authorization.sql` | 10643 | `7ed1c7f2f34dee278ab092d1f90d42186edac4c4bc31d039f9ab8f458c932f76` | `abfecdbf936ca60cad36aa9e49e80848e3751238` |
| 53 | `20261204200000_r14_union_of_active_grants.sql` | 5309 | `40a0d11f5c919f1f773cbb214544dc98c2a722ad6e5673df978f771b038b1d26` | `c3f8753ea6ecb48f7f900524effe1d853ce18177` |
| 54 | `20261204210000_r14_check_gate_per_assignment.sql` | 12579 | `3dba720ecf37903142dac3578f9cc91c7f6294089143199c194f7e5dff61eceb` | `fc09371d7d8d821f0efc48d699ae25da25a7df65` |
| 55 | `20261204220000_r21_realtime_publication_boundary.sql` | 659 | `ae3000922393f86fc555bd5f2693da16483a4b07541e728882231d83a888b462` | `ef5169811a3d96d0eacf86b62e43f115f0287f9d` |
| 56 | `20261204230000_r21_private_channel_admission.sql` | 1070 | `bd9a3addc5400a73a6173d463ef260d49eb3e6aa12c6d6b218ecdc887de0ea2a` | `1ba82b7fa41240b715fd76b637df38ab81071863` |
| 57 | `20261205000000_r32_notification_persistence.sql` | 16168 | `fd4b508e6683cca53be7141d89344e028270bc9601dfb8ee53b74b8cc474d6fd` | `b6c9108946a156db891a21a25ef2b6e472491f9e` |
| 58 | `20261205010000_r32_recipient_legacy_scope.sql` | 2198 | `165c0125132b0f9534dff141f093d37c2fa2456f059c4a4917494021de7e850a` | `1d88e1ce99a337d7fa41179f14bda299f1451433` |
| 59 | `20261205020000_r35_device_registry.sql` | 11480 | `f2bc41ab9f981b0533506b2b4b476bcdc37d45cc998cfb924d746214647b7b96` | `285d0abf9e151b44c8df3896dfade1b434c7c22f` |
| 60 | `20261205030000_r36b_device_proof.sql` | 22396 | `032c33ee79efbfe764d765101b2eff0ffc3b29514f7b3387a0bd44d3810df662` | `1c4a8b79b84b4317a6f3025d329853d36617e75f` |
| 61 | `20261205040000_r36c_transactional_outbox.sql` | 14740 | `32a898331a77ca0203b06ce0be36e9550fe9bc710dbc2eab9327f2778f1e4fbf` | `b94b8cd2fda1ac22a61b3792fc87ff4603c6cea8` |
| 62 | `20261205050000_r36d_simulated_worker.sql` | 10926 | `755301d9c53ac457b87ddad7561f9214ceb9792ab89eef7a0e5f2ead26dd885b` | `60150fa8815ce1b145ed18e5794cca849ab7afc7` |
| 63 | `20261205060000_r36f3_fid_proof_contract.sql` | 19877 | `a1a53c86d1991fdb9be30debda14dcc681c63485b7b46619161e01099c237234` | `ebf772efb4320540e86f2d4e2a64135382dcd25d` |
| 64 | `20261207190000_r36f4_attestation_challenge_store.sql` | 6093 | `a63435ab2bdd660d146e3fb95f82937a5082d7f7726822dd098db9f31340583a` | `900e856ed0af058f94af62cb9591f4d821478dcb` |
| 65 | `20261207194500_r36f4_attestation_challenge_regex_fix.sql` | 4352 | `a9a95f09fa8841f2777ac18e429c66806ea32d939cc4d8ab6b4b395c6041cab5` | `7e90c4d8da6a87e736d80472a082a7a415759664` |
| 66 | `20261207232803_r36f4_enrollment_persistence.sql` | 10558 | `8a5854cd9928c485709adf424996927350ecdde11f68dda17f0d5f9ebdd4bcea` | `fe9d82beef690d07b5404f3b5f06b6752730be73` |
| 67 | `20261208000905_r36f4_enrollment_service_identities.sql` | 6845 | `0d6b9ed3d14a4cb9bbf7ade3bc3dac0126b31594ca0649acfeae131e49a0dd49` | `304f18a9a901b9ac6b268eae2cfc45fe165ea12c` |
| 68 | `20261208012131_r36f4_enrollment_live_session.sql` | 1460 | `2f987553fe5526905aca2f6b2b5496f11b727f1dd7033c5fdd0d7b13f656eb37` | `94213cf3392d84144841d956515319389404e63b` |
| 69 | `20261208171713_r36f4_enrollment_retention.sql` | 4559 | `f55717b5f894feba34b759b75ccc999958f326f6062baf8f9c87d4667caf3ece` | `1afadb1917e1cbfa7c14e2b558e1be2633d70312` |
| 70 | `20261209192737_r42_financial_snapshot.sql` | 36696 | `353dd8230544f2326915f12ff9f246f6c1ce16d0ccb700ca61a5eda090a43330` | `73cfd2727d37a7dfaca43d6172599025c26699a2` |
| 71 | `20261209202749_r42_snapshot_capacity.sql` | 4605 | `4c553ac00f85213aeca49d8038e5868d8d8820b54b9649c80d029ed3c2f186cf` | `6ae7e4103a1c928ec6eae0ac29751bc43d8bea5f` |
| 72 | `20261209212729_r42_fixed_helper_search_path.sql` | 1047 | `19cb1f012131f33c4f35208336a52d6ccdbf662951022a46ec213b89fab5f67f` | `d7f2a132780dc2fbb3adc0c37a216e7f4cc6397c` |
| 73 | `20261210161937_r44b2_financial_capture.sql` | 13908 | `0d96f0db07b877f2603750d2e5b9209cd68a676f624c163773d81360598e71b9` | `d95a19a374696b08f7871c6ad3c07184f26bbaf4` |
| 74 | `20261211001500_r44b2_capture_nestloop.sql` | 5918 | `27b54327aee86dc8cddec94cb87b4f942876c24c1c7ba2a699713e596257f243` | `f1501afd43682c9d019ad44ae4c9907fc278be9f` |
| 75 | `20261211004500_r44b2_passage_passengers_passage_idx.sql` | 1786 | `26c1daf206fc777e4d5379e745bd1b69b87db1caafae147c1027c4ca5f64bd78` | `0a6420cefcf406d31cb0703561bd3d4c2854b207` |
| 76 | `20261211013000_beta_inapp_push_suspend.sql` | 7717 | `4818a450291af0e44277e49ec7a324fecc61a99c5e0798a09b484e8ab07af1ee` | `c141736602d33df01b1b50076ac7b3411da43652` |
| 77 | `20261211020000_beta_inapp_open_context_block.sql` | 2374 | `408ae6b73dfbc71f260345ce5fc8eac99288792a2f3abd8807b1b310cc2bba90` | `3dd44ce1d86b023ee5730af9e68f9195e5199e9d` |
| 78 | `20261211023000_beta_inapp_expand_gate.sql` | 3436 | `c41681d056f1eabb5b68d4f320980b412bff7690e7654003128ffeea27773ae2` | `a6b8b255c72de57739cc2aac96c42a09086c848e` |
| 79 | `20261212020618_r53_contextual_colo_seat_occupancy.sql` | 18835 | `afb2d66e212e311d386f21b21bcec2ed25b08ea353e7690d98b491eef25dda94` | `4463ed14e93ec03c3ed08c546857a5970595b9dd` |
| 80 | `20261212065635_r54_capture_generic_plan.sql` | 1573 | `47977ad6de3b1d433135cce2d359b0ff2cc7ec1222d22f16e958dc5fb40158a1` | `042dcd6c1c21b8f985bb36bdfa61d867a5347fea` |
| 81 | `20261212151320_r54_receipt_gc.sql` | 15514 | `e8736e305d4915f487fd14301859201d6d9d951fb8a4f3b3cfee5d62cf3d5c52` | `c497dfb669c77d9ea8b741d6d230763188e865cc` |
| 82 | `20261212212959_r54_financial_identity_sets.sql` | 5842 | `16ed9b5adf72e2f7c13c5baf50533229b295490e19d5584118a5a1c771222922` | `80c2e7de226e2c6adac3c92ebe1b3efcdb210d8b` |
| 83 | `20261213005021_r54_legacy_summary_lateral.sql` | 2004 | `7a335834a3e34a7a74795d8b985c8093440d40f4cad393dc96d83c91588b5256` | `8f9c05aedb09b3d56b17b02c6a98fc9c8d85b24c` |

Machine-readable twin: [r61-migration-hashes.json](r61-migration-hashes.json).

## 6. Workflows / CI gate surface

Six workflows on `sct/r5-integrated` (exact ref, no wildcard):

1. Flutter CI — analyze/test + Android/Web/Windows builds  
2. Supabase Database Validation — PG17 migrations + pgTAP  
3. Supabase Realtime Transport Validation  
4. R3.6-F2 Firebase SDK Probe  
5. R3.6-F4 Secret Scan  
6. R3.6-F4 Session Gate Preflight  

**11 jobs** green on docs tip `afdb389`. Functional R5 evidence remains `290f065` (J01–J12 / R58 / M83).

## 7. Application / Beta contracts

| Contract | State |
|----------|-------|
| `BetaInAppOnly.pushSuspended` | `true` (compile-time) |
| Default `SCT_BACKEND` | local until remote operational integration authorized |
| Remote Auth dart-defines | `SUPABASE_URL` + `SUPABASE_ANON_KEY` only (publishable); never service_role in app |
| Push / FCM / worker real | OFF for Beta |
| F4 E2–E8 / F5 / R7–R10 | out of R6 scope |
| Permissions matrix | [permissions.md](permissions.md) — preserve; Helper financial read; captains no finance |

## 8. Gaps feeding later R6 stages

| Stage | Inventory finding |
|-------|-------------------|
| R6.2 | Pilot ~5 users / ~100 passengers; R4 volumes 5001 retained as stress baseline; Free plan limits must be compared; paid upgrade needs Nestor |
| R6.3 | PG backups ≠ Storage object bytes; PITR typically paid — document before buy |
| R6.4 | 83 local migrations ready; remote apply requires confirmed empty/compatible project + explicit authorize |
| R6.5 | Homologation env = SP project + synthetic data only; blocked on R6-HOST-AUTH |
| R6.6 | Custom SMTP, confirm email, Google OAuth, redirect allowlist still Dashboard work |
| R6.7 | Local RLS/pgTAP strong; remote advisor/RLS re-proof after apply |
| R6.8 | Bucket defined in migrations; remote creation claimed absent historically |
| R6.9 | Hosted Realtime must disable public access; Push stays fail-closed |
| R6.10 | Preserve 8s CAPTURE; residual 57014 contention risk documented in R5 |
| R6.11 | Controlled Beta prep only; no real-user publish |
| R6.12 | Consolidated evidence; functional checkpoint SHA; stop |

## 9. Freeze / safety

Do not alter: `main`, `sct/android-web-windows`, `sct/beta-inapp-only`, `sct/r36f4-preflight`. Do not delete projects, destroy real data, or touch non-SCT systems. Never print secrets/tokens/connection strings.

## 10. R6.1 decision

**R6.1 documentary inventory APPROVED for technical advance to R6.2.** Hosted confirmation remains open under blocker **R6-HOST-AUTH**. No remote mutate performed. No new migration. No timeout/volume/assert change.
