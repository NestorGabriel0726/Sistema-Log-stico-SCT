#!/usr/bin/env python3
"""
Fase E.1B.2 — Verificador de concorrência real multi-sessão (PostgreSQL).

Abre sessões independentes reais via `psql` contra um banco temporário isolado
do stack local (`127.0.0.1:54322`), diferenciando explicitamente:
  1. Bloqueio normal em fila de lock (`pg_stat_activity.wait_event_type = 'Lock'`);
  2. Confirmação real do `COMMIT` da Sessão 1 (command tag `COMMIT`, sem `ROLLBACK`/erro);
  3. Rejeição determinística por regra financeira (`SQLSTATE P0001`), garantindo
     ausência de aborto por deadlock (`SQLSTATE 40P01`);
  4. Estado final efetivamente persistido no banco após o término de ambas as
     sessões em cada cenário (C1 a C9) + auditoria global de invariantes ao final.
"""

from __future__ import annotations

import os
import subprocess
import sys
import threading
import time

ADMIN_DSN = os.environ.get(
    "SCT_LOCAL_PG_ADMIN_DSN",
    "postgresql://postgres:postgres@127.0.0.1:54322/postgres",
)
TEST_DB = "sct_e1b2_concurrency_test"
TEST_DSN = f"postgresql://postgres:postgres@127.0.0.1:54322/{TEST_DB}"


def run_sql(dsn: str, sql: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["psql", dsn, "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1", "-c", sql],
        text=True,
        capture_output=True,
        check=False,
    )


def query_scalar(dsn: str, sql: str) -> str:
    res = run_sql(dsn, sql)
    if res.returncode != 0:
        raise RuntimeError(f"SQL query failed: {res.stderr}\nQuery: {sql}")
    return res.stdout.strip()


class PsqlSession:
    """
    Sessão interativa persistente `psql` representando uma conexão TCP dedicada.
    Executa sem `-q` e com `stderr` unificado para expor command tags reais
    (`BEGIN`, `INSERT 0 1`, `UPDATE 1`, `COMMIT`, `ROLLBACK`) e qualquer `ERROR:`.
    """

    def __init__(self, dsn: str, app_name: str) -> None:
        env = os.environ.copy()
        env["PGAPPNAME"] = app_name
        self.app_name = app_name
        self.proc = subprocess.Popen(
            ["psql", dsn, "-X", "-t", "-A", "-v", "VERBOSITY=verbose"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
            env=env,
        )
        pid_out = self.exec_sync("SELECT pg_backend_pid();").strip().splitlines()[0]
        self.pid = int(pid_out)

    def exec_sync(self, sql: str, marker: str = "__SYNC_DONE__") -> str:
        assert self.proc.stdin is not None
        assert self.proc.stdout is not None
        self.proc.stdin.write(f"{sql}\n\\echo {marker}\n")
        self.proc.stdin.flush()
        lines: list[str] = []
        while True:
            line = self.proc.stdout.readline()
            if not line:
                break
            stripped = line.rstrip("\n")
            if stripped == marker:
                break
            lines.append(stripped)
        return "\n".join(lines)

    def close(self) -> None:
        if self.proc.poll() is None and self.proc.stdin is not None:
            try:
                self.proc.stdin.write("\\q\n")
                self.proc.stdin.flush()
                self.proc.wait(timeout=3)
            except Exception:
                self.proc.kill()


def run_async_command(dsn: str, app_name: str, sql: str, out_box: dict[str, object]) -> None:
    env = os.environ.copy()
    env["PGAPPNAME"] = app_name
    proc = subprocess.Popen(
        [
            "psql",
            dsn,
            "-X",
            "-q",
            "-t",
            "-A",
            "-v",
            "ON_ERROR_STOP=1",
            "-v",
            "VERBOSITY=verbose",
            "-c",
            sql,
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=env,
    )
    out_box["proc"] = proc
    stdout, stderr = proc.communicate()
    out_box["returncode"] = proc.returncode
    out_box["stdout"] = stdout
    out_box["stderr"] = stderr


def wait_app_locked(observer_dsn: str, app_name: str, timeout_s: float = 5.0) -> bool:
    deadline = time.monotonic() + timeout_s
    query = (
        "SELECT CASE WHEN count(*) > 0 THEN 'LOCKED' ELSE 'WAIT' END "
        "FROM pg_stat_activity "
        f"WHERE application_name = '{app_name}' "
        "AND state = 'active' AND wait_event_type = 'Lock';"
    )
    while time.monotonic() < deadline:
        res = run_sql(observer_dsn, query)
        if res.returncode == 0 and res.stdout.strip() == "LOCKED":
            return True
        time.sleep(0.03)
    return False


def assert_true(cond: bool, msg: str) -> None:
    if not cond:
        raise AssertionError(f"FAIL: {msg}")
    print(f"ok - {msg}")


def assert_s1_step_ok(output: str, expected_tag_prefix: str, label: str) -> None:
    cleaned = output.strip()
    has_error = (
        "ERROR:" in cleaned
        or "FATAL:" in cleaned
        or "40P01" in cleaned
        or "ROLLBACK" in cleaned
    )
    assert_true(
        not has_error and cleaned.startswith(expected_tag_prefix),
        f"{label} (tag={cleaned!r})",
    )


def commit_s1_and_verify(s1: PsqlSession, scenario_code: str) -> None:
    commit_out = s1.exec_sync("COMMIT;").strip()
    is_valid_commit = (
        commit_out == "COMMIT"
        and "ROLLBACK" not in commit_out
        and "ERROR:" not in commit_out
        and "40P01" not in commit_out
    )
    assert_true(
        is_valid_commit,
        f"{scenario_code}: COMMIT da Sessão 1 confirmado explicitamente (resultado={commit_out!r})",
    )


def assert_s2_financial_rejection_no_deadlock(
    box: dict[str, object],
    expected_error_code: str,
    scenario_code: str,
    description: str,
) -> None:
    rc = box.get("returncode")
    stderr = str(box.get("stderr", ""))
    no_deadlock = "40P01" not in stderr and "deadlock detected" not in stderr.lower()
    assert_true(
        no_deadlock,
        f"{scenario_code}: Sessão 2 não sofreu deadlock 40P01",
    )
    assert_true(
        rc != 0 and "P0001" in stderr and expected_error_code in stderr,
        f"{scenario_code}: {description} (SQLSTATE P0001 / {expected_error_code})",
    )


def setup_seed() -> None:
    seed_sql = """
    DO $$
    DECLARE
        v_cong UUID := 'c0000000-0000-4000-8000-000000000001';
        v_admin UUID := 'c0001000-0000-4000-8000-000000000001';
        v_ev UUID := 'c0002000-0000-4000-8000-000000000001';
        v_d1 UUID := 'c0003000-0000-4000-8000-000000000001';
        v_d2 UUID := 'c0003000-0000-4000-8000-000000000002';
        v_pe1 UUID := 'c0005000-0000-4000-8000-000000000001';
        v_pe2 UUID := 'c0005000-0000-4000-8000-000000000002';
        v_pe3 UUID := 'c0005000-0000-4000-8000-000000000003';
        v_pass UUID := 'c0006000-0000-4000-8000-000000000001';
        v_ep1 UUID := 'c0007000-0000-4000-8000-000000000001';
        v_ep2 UUID := 'c0007000-0000-4000-8000-000000000002';
        v_ep3 UUID := 'c0007000-0000-4000-8000-000000000003';
    BEGIN
        INSERT INTO auth.users (id, email) VALUES (v_admin, 'conc-admin@example.test');
        INSERT INTO public.profiles (id, full_name, email)
        VALUES (v_admin, 'Conc Admin', 'conc-admin@example.test')
        ON CONFLICT (id) DO NOTHING;

        INSERT INTO public.congregations (id, name, city, state)
        VALUES (v_cong, 'Cong Concurrency', 'SP', 'SP');

        INSERT INTO public.congregation_members (congregation_id, user_id, role, status)
        VALUES (v_cong, v_admin, 'ADMIN', 'ACTIVE');

        INSERT INTO public.events (
            id, congregation_id, theme, type, start_date, end_date,
            daily_fare_cents, minimum_paying_age, status, created_by
        ) VALUES (
            v_ev, v_cong, 'Conc Event', 'REGIONAL_CONVENTION',
            '2027-09-10', '2027-09-11', 10000, 6, 'OPEN', v_admin
        );

        INSERT INTO public.event_days (id, event_id, event_date, label, sequence_order) VALUES
            (v_d1, v_ev, '2027-09-10', 'Dia 1', 1),
            (v_d2, v_ev, '2027-09-11', 'Dia 2', 2);

        INSERT INTO public.people (id, congregation_id, full_name, normalized_name, birth_date) VALUES
            (v_pe1, v_cong, 'Pax Um', 'pax um', '1990-01-01'),
            (v_pe2, v_cong, 'Pax Dois', 'pax dois', '1991-01-01'),
            (v_pe3, v_cong, 'Pax Tres', 'pax tres', '1992-01-01');

        INSERT INTO public.passages (id, event_id, buyer_person_id, buyer_name_snapshot, status, created_by)
        VALUES (v_pass, v_ev, v_pe1, 'Pax Um', 'ACTIVE', v_admin);

        INSERT INTO public.event_passengers (id, event_id, person_id, full_name_snapshot, birth_date_snapshot, category, status) VALUES
            (v_ep1, v_ev, v_pe1, 'Pax Um', '1990-01-01', 'ADULT', 'ACTIVE'),
            (v_ep2, v_ev, v_pe2, 'Pax Dois', '1991-01-01', 'ADULT', 'ACTIVE'),
            (v_ep3, v_ev, v_pe3, 'Pax Tres', '1992-01-01', 'ADULT', 'ACTIVE');

        INSERT INTO public.passage_passengers (passage_id, event_passenger_id) VALUES
            (v_pass, v_ep1),
            (v_pass, v_ep2),
            (v_pass, v_ep3);

        INSERT INTO public.passenger_days (id, event_passenger_id, event_day_id) VALUES
            ('c0008000-0000-4000-8000-000000000001', v_ep1, v_d1),
            ('c0008000-0000-4000-8000-000000000002', v_ep1, v_d2),
            ('c0008000-0000-4000-8000-000000000003', v_ep2, v_d1),
            ('c0008000-0000-4000-8000-000000000004', v_ep2, v_d2),
            ('c0008000-0000-4000-8000-000000000005', v_ep3, v_d1),
            ('c0008000-0000-4000-8000-000000000006', v_ep3, v_d2);

        INSERT INTO public.payments (id, passage_id, amount_cents, payment_method, allocations_known) VALUES
            ('c0009000-0000-4000-8000-000000000001', v_pass, 10000, 'PIX', true),
            ('c0009000-0000-4000-8000-000000000002', v_pass, 10000, 'PIX', true),
            ('c0009000-0000-4000-8000-000000000003', v_pass, 10000, 'PIX', true),
            ('c0009000-0000-4000-8000-000000000004', v_pass, 10000, 'PIX', true),
            ('c0009000-0000-4000-8000-000000000005', v_pass, 10000, 'PIX', true),
            ('c0009000-0000-4000-8000-000000000006', v_pass, 10000, 'PIX', true),
            ('c0009000-0000-4000-8000-000000000007', v_pass, 10000, 'PIX', true);
    END;
    $$;
    """
    res = run_sql(TEST_DSN, seed_sql)
    if res.returncode != 0:
        raise RuntimeError(f"Seed failed: {res.stderr}")


def provision_isolated_db() -> None:
    run_sql(
        ADMIN_DSN,
        f"SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '{TEST_DB}';",
    )
    run_sql(ADMIN_DSN, f"DROP DATABASE IF EXISTS {TEST_DB};")
    cr = run_sql(ADMIN_DSN, f"CREATE DATABASE {TEST_DB} TEMPLATE template0;")
    if cr.returncode != 0:
        raise RuntimeError(f"CREATE DATABASE failed: {cr.stderr}")

    db_container = subprocess.run(
        ["docker", "ps", "--filter", "name=supabase_db", "--format", "{{.Names}}"],
        text=True,
        capture_output=True,
        check=True,
    ).stdout.strip().splitlines()[0]

    dump = subprocess.run(
        [
            "docker",
            "exec",
            db_container,
            "pg_dump",
            "-U",
            "postgres",
            "--schema-only",
            "--no-owner",
            "--no-privileges",
            "postgres",
        ],
        text=True,
        capture_output=True,
        check=False,
    )
    if dump.returncode != 0:
        raise RuntimeError(f"pg_dump failed: {dump.stderr}")

    restore = subprocess.run(
        ["psql", TEST_DSN, "-X", "-q"],
        input=dump.stdout,
        text=True,
        capture_output=True,
        check=False,
    )
    if restore.returncode != 0:
        raise RuntimeError(f"Schema restore failed: {restore.stderr}")


def main() -> int:
    provision_isolated_db()
    try:
        setup_seed()

        # -----------------------------------------------------------------
        # Cenário 1 (B1): Sessão 1 insere rateio (10000) sem commitar;
        # Sessão 2 tenta reduzir amount_cents do pagamento para 4000.
        # -----------------------------------------------------------------
        s1 = PsqlSession(TEST_DSN, "e1b2_s1_c1")
        try:
            assert_s1_step_ok(s1.exec_sync("BEGIN;"), "BEGIN", "C1: S1 BEGIN")
            assert_s1_step_ok(
                s1.exec_sync(
                    "INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents) "
                    "VALUES ('c0009000-0000-4000-8000-000000000001', 'c0008000-0000-4000-8000-000000000001', 10000);"
                ),
                "INSERT 0 1",
                "C1: S1 INSERT payment_allocations (10000)",
            )
            box: dict[str, object] = {}
            t2 = threading.Thread(
                target=run_async_command,
                args=(
                    TEST_DSN,
                    "e1b2_s2_c1",
                    "UPDATE public.payments SET amount_cents = 4000 "
                    "WHERE id = 'c0009000-0000-4000-8000-000000000001';",
                    box,
                ),
            )
            t2.start()
            locked = wait_app_locked(TEST_DSN, "e1b2_s2_c1")
            assert_true(locked, "C1 (B1): Sessão 2 entrou em bloqueio normal de Lock durante INSERT concorrente de rateio")
            commit_s1_and_verify(s1, "C1")
            t2.join(timeout=5)

            assert_s2_financial_rejection_no_deadlock(
                box,
                "PAYMENT_AMOUNT_BELOW_ALLOCATED_SUM",
                "C1 (B1)",
                "Redução concorrente de amount_cents rejeitada por regra financeira",
            )
            state_c1 = query_scalar(
                TEST_DSN,
                "SELECT py.amount_cents || ':' || py.allocations_known || ':' || py.status || ':' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa WHERE pa.payment_id = py.id), 0) || ':' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa JOIN public.payments p2 ON p2.id = pa.payment_id "
                "WHERE pa.passenger_day_id = 'c0008000-0000-4000-8000-000000000001' AND p2.status = 'ACTIVE'), 0) "
                "FROM public.payments py WHERE py.id = 'c0009000-0000-4000-8000-000000000001';",
            )
            assert_true(
                state_c1 == "10000:true:ACTIVE:10000:10000",
                f"C1 estado persistido verificado (amount=10000, known=true, status=ACTIVE, pay_alloc=10000, day_alloc=10000 -> {state_c1})",
            )
        finally:
            s1.close()

        # -----------------------------------------------------------------
        # Cenário 2 (B1): Sessão 1 insere rateio (5000) sem commitar;
        # Sessão 2 tenta regredir allocations_known = false concorrentemente.
        # -----------------------------------------------------------------
        s1 = PsqlSession(TEST_DSN, "e1b2_s1_c2")
        try:
            assert_s1_step_ok(s1.exec_sync("BEGIN;"), "BEGIN", "C2: S1 BEGIN")
            assert_s1_step_ok(
                s1.exec_sync(
                    "INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents) "
                    "VALUES ('c0009000-0000-4000-8000-000000000002', 'c0008000-0000-4000-8000-000000000002', 5000);"
                ),
                "INSERT 0 1",
                "C2: S1 INSERT payment_allocations (5000)",
            )
            box = {}
            t2 = threading.Thread(
                target=run_async_command,
                args=(
                    TEST_DSN,
                    "e1b2_s2_c2",
                    "UPDATE public.payments SET allocations_known = false "
                    "WHERE id = 'c0009000-0000-4000-8000-000000000002';",
                    box,
                ),
            )
            t2.start()
            locked = wait_app_locked(TEST_DSN, "e1b2_s2_c2")
            assert_true(locked, "C2 (B1): Sessão 2 entrou em bloqueio normal de Lock ao tentar regredir allocations_known")
            commit_s1_and_verify(s1, "C2")
            t2.join(timeout=5)

            assert_s2_financial_rejection_no_deadlock(
                box,
                "LEGACY_PAYMENT_CANNOT_HAVE_ALLOCATIONS",
                "C2 (B1)",
                "Regressão concorrente de allocations_known rejeitada por regra financeira",
            )
            state_c2 = query_scalar(
                TEST_DSN,
                "SELECT py.amount_cents || ':' || py.allocations_known || ':' || py.status || ':' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa WHERE pa.payment_id = py.id), 0) || ':' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa JOIN public.payments p2 ON p2.id = pa.payment_id "
                "WHERE pa.passenger_day_id = 'c0008000-0000-4000-8000-000000000002' AND p2.status = 'ACTIVE'), 0) "
                "FROM public.payments py WHERE py.id = 'c0009000-0000-4000-8000-000000000002';",
            )
            assert_true(
                state_c2 == "10000:true:ACTIVE:5000:5000",
                f"C2 estado persistido verificado (amount=10000, known=true, status=ACTIVE, pay_alloc=5000, day_alloc=5000 -> {state_c2})",
            )
        finally:
            s1.close()

        # -----------------------------------------------------------------
        # Cenário 3 (B1): Estorno VOIDED concorrente durante criação de rateio
        # (Sessão 1 inicia rateio primeiro; Sessão 2 dispara estorno durante o voo).
        # -----------------------------------------------------------------
        s1 = PsqlSession(TEST_DSN, "e1b2_s1_c3")
        try:
            assert_s1_step_ok(s1.exec_sync("BEGIN;"), "BEGIN", "C3: S1 BEGIN")
            assert_s1_step_ok(
                s1.exec_sync(
                    "INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents) "
                    "VALUES ('c0009000-0000-4000-8000-000000000003', 'c0008000-0000-4000-8000-000000000003', 8000);"
                ),
                "INSERT 0 1",
                "C3: S1 INSERT payment_allocations (8000)",
            )
            box = {}
            t2 = threading.Thread(
                target=run_async_command,
                args=(
                    TEST_DSN,
                    "e1b2_s2_c3",
                    "UPDATE public.payments SET status = 'VOIDED', void_reason = 'Estorno concorrente' "
                    "WHERE id = 'c0009000-0000-4000-8000-000000000003';",
                    box,
                ),
            )
            t2.start()
            locked = wait_app_locked(TEST_DSN, "e1b2_s2_c3")
            assert_true(locked, "C3 (B1): Sessão 2 entrou em bloqueio normal de Lock ao tentar estornar durante criação de rateio")
            commit_s1_and_verify(s1, "C3")
            t2.join(timeout=5)

            assert_s2_financial_rejection_no_deadlock(
                box,
                "CONCURRENT_PAYMENT_ALLOCATION_MODIFICATION",
                "C3 (B1)",
                "Estorno iniciado sobre estado obsoleto durante criação concorrente de rateio rejeitado",
            )
            state_c3 = query_scalar(
                TEST_DSN,
                "SELECT py.amount_cents || ':' || py.allocations_known || ':' || py.status || ':' || "
                "(py.voided_at IS NULL) || ':' || (py.void_reason IS NULL) || ':' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa WHERE pa.payment_id = py.id), 0) || ':' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa JOIN public.payments p2 ON p2.id = pa.payment_id "
                "WHERE pa.passenger_day_id = 'c0008000-0000-4000-8000-000000000003' AND p2.status = 'ACTIVE'), 0) "
                "FROM public.payments py WHERE py.id = 'c0009000-0000-4000-8000-000000000003';",
            )
            assert_true(
                state_c3 == "10000:true:ACTIVE:true:true:8000:8000",
                f"C3 estado persistido verificado (pagamento segue ACTIVE sem voided_at/void_reason, pay_alloc=8000, day_alloc=8000 -> {state_c3})",
            )
        finally:
            s1.close()

        # -----------------------------------------------------------------
        # Cenário 4 (B1 inverso): Sessão 1 inicia estorno VOIDED primeiro;
        # Sessão 2 tenta criar rateio concorrentemente.
        # -----------------------------------------------------------------
        s1 = PsqlSession(TEST_DSN, "e1b2_s1_c4")
        try:
            assert_s1_step_ok(s1.exec_sync("BEGIN;"), "BEGIN", "C4: S1 BEGIN")
            assert_s1_step_ok(
                s1.exec_sync(
                    "UPDATE public.payments SET status = 'VOIDED', void_reason = 'Estorno primeiro' "
                    "WHERE id = 'c0009000-0000-4000-8000-000000000004';"
                ),
                "UPDATE 1",
                "C4: S1 UPDATE payments VOIDED",
            )
            box = {}
            t2 = threading.Thread(
                target=run_async_command,
                args=(
                    TEST_DSN,
                    "e1b2_s2_c4",
                    "INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents) "
                    "VALUES ('c0009000-0000-4000-8000-000000000004', 'c0008000-0000-4000-8000-000000000004', 2000);",
                    box,
                ),
            )
            t2.start()
            locked = wait_app_locked(TEST_DSN, "e1b2_s2_c4")
            assert_true(locked, "C4 (B1 inverso): Sessão 2 entrou em bloqueio normal de Lock ao tentar alocar durante estorno concorrente")
            commit_s1_and_verify(s1, "C4")
            t2.join(timeout=5)

            assert_s2_financial_rejection_no_deadlock(
                box,
                "VOIDED_PAYMENT_CANNOT_RECEIVE_ALLOCATIONS",
                "C4 (B1 inverso)",
                "Rateio concorrente em pagamento recém-estornado rejeitado por regra financeira",
            )
            state_c4 = query_scalar(
                TEST_DSN,
                "SELECT py.amount_cents || ':' || py.allocations_known || ':' || py.status || ':' || "
                "(py.voided_at IS NOT NULL) || ':' || "
                "(SELECT count(*) || ':' || COALESCE(sum(pa.amount_cents), 0) FROM public.payment_allocations pa WHERE pa.payment_id = py.id) || ':' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa WHERE pa.passenger_day_id = 'c0008000-0000-4000-8000-000000000004'), 0) "
                "FROM public.payments py WHERE py.id = 'c0009000-0000-4000-8000-000000000004';",
            )
            assert_true(
                state_c4 == "10000:true:VOIDED:true:0:0:0",
                f"C4 estado persistido verificado (status=VOIDED, voided_at preenchido, zero destinações gravadas -> {state_c4})",
            )
        finally:
            s1.close()

        # -----------------------------------------------------------------
        # Cenário 5 (Dois pagamentos distintos concorrendo pelo mesmo passenger_day_id):
        # Sessão 1 destina 6000; Sessão 2 tenta destinar 6000 simultaneamente (diária 10000).
        # -----------------------------------------------------------------
        s1 = PsqlSession(TEST_DSN, "e1b2_s1_c5")
        try:
            assert_s1_step_ok(s1.exec_sync("BEGIN;"), "BEGIN", "C5: S1 BEGIN")
            assert_s1_step_ok(
                s1.exec_sync(
                    "INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents) "
                    "VALUES ('c0009000-0000-4000-8000-000000000005', 'c0008000-0000-4000-8000-000000000005', 6000);"
                ),
                "INSERT 0 1",
                "C5: S1 INSERT payment_allocations (6000)",
            )
            box = {}
            t2 = threading.Thread(
                target=run_async_command,
                args=(
                    TEST_DSN,
                    "e1b2_s2_c5",
                    "INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents) "
                    "VALUES ('c0009000-0000-4000-8000-000000000006', 'c0008000-0000-4000-8000-000000000005', 6000);",
                    box,
                ),
            )
            t2.start()
            locked = wait_app_locked(TEST_DSN, "e1b2_s2_c5")
            assert_true(locked, "C5 (2 pagamentos): Sessão 2 entrou em bloqueio normal de Lock sobre a mesma passagem/passenger_day")
            commit_s1_and_verify(s1, "C5")
            t2.join(timeout=5)

            assert_s2_financial_rejection_no_deadlock(
                box,
                "PASSENGER_DAY_ALLOCATION_EXCEEDS_DAILY_FARE",
                "C5 (2 pagamentos)",
                "Segundo pagamento concorrente rejeitado ao tentar ultrapassar a tarifa diária",
            )
            state_c5 = query_scalar(
                TEST_DSN,
                "SELECT "
                "(SELECT status || ':' || COALESCE((SELECT sum(amount_cents) FROM public.payment_allocations WHERE payment_id = p5.id), 0) "
                " FROM public.payments p5 WHERE p5.id = 'c0009000-0000-4000-8000-000000000005') || '|' || "
                "(SELECT status || ':' || COALESCE((SELECT sum(amount_cents) FROM public.payment_allocations WHERE payment_id = p6.id), 0) "
                " FROM public.payments p6 WHERE p6.id = 'c0009000-0000-4000-8000-000000000006') || '|' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa JOIN public.payments py ON py.id = pa.payment_id "
                " WHERE pa.passenger_day_id = 'c0008000-0000-4000-8000-000000000005' AND py.status = 'ACTIVE'), 0) || '|' || "
                "(SELECT daily_fare_cents FROM public.events WHERE id = 'c0002000-0000-4000-8000-000000000001');",
            )
            assert_true(
                state_c5 == "ACTIVE:6000|ACTIVE:0|6000|10000",
                f"C5 estado persistido verificado (P5=6000, P6=0, day_alloc=6000 <= fare=10000 -> {state_c5})",
            )
        finally:
            s1.close()

        # -----------------------------------------------------------------
        # Cenário 6 (B3): Sessão 1 insere rateio de 10000 (segura events FOR SHARE);
        # Sessão 2 tenta reduzir events.daily_fare_cents para 7000 concorrentemente.
        # -----------------------------------------------------------------
        s1 = PsqlSession(TEST_DSN, "e1b2_s1_c6")
        try:
            assert_s1_step_ok(s1.exec_sync("BEGIN;"), "BEGIN", "C6: S1 BEGIN")
            assert_s1_step_ok(
                s1.exec_sync(
                    "INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents) "
                    "VALUES ('c0009000-0000-4000-8000-000000000007', 'c0008000-0000-4000-8000-000000000006', 10000);"
                ),
                "INSERT 0 1",
                "C6: S1 INSERT payment_allocations (10000)",
            )
            box = {}
            t2 = threading.Thread(
                target=run_async_command,
                args=(
                    TEST_DSN,
                    "e1b2_s2_c6",
                    "UPDATE public.events SET daily_fare_cents = 7000 "
                    "WHERE id = 'c0002000-0000-4000-8000-000000000001';",
                    box,
                ),
            )
            t2.start()
            locked = wait_app_locked(TEST_DSN, "e1b2_s2_c6")
            assert_true(locked, "C6 (B3): UPDATE events entrou em bloqueio normal de Lock aguardando events FOR SHARE")
            commit_s1_and_verify(s1, "C6")
            t2.join(timeout=5)

            assert_s2_financial_rejection_no_deadlock(
                box,
                "EVENT_DAILY_FARE_BELOW_ACTIVE_ALLOCATIONS",
                "C6 (B3)",
                "Redução concorrente de daily_fare_cents abaixo do rateio recém-confirmado rejeitada",
            )
            state_c6 = query_scalar(
                TEST_DSN,
                "SELECT e.daily_fare_cents || ':' || py.amount_cents || ':' || py.status || ':' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa WHERE pa.payment_id = py.id), 0) || ':' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa JOIN public.payments p2 ON p2.id = pa.payment_id "
                "WHERE pa.passenger_day_id = 'c0008000-0000-4000-8000-000000000006' AND p2.status = 'ACTIVE'), 0) "
                "FROM public.events e, public.payments py "
                "WHERE e.id = 'c0002000-0000-4000-8000-000000000001' "
                "AND py.id = 'c0009000-0000-4000-8000-000000000007';",
            )
            assert_true(
                state_c6 == "10000:10000:ACTIVE:10000:10000",
                f"C6 estado persistido verificado (daily_fare=10000 preservada, pay_alloc=10000, day_alloc=10000 -> {state_c6})",
            )
        finally:
            s1.close()

        # -----------------------------------------------------------------
        # Cenário 7 (B1): Estorno VOIDED concorrente durante UPDATE de rateio existente.
        # -----------------------------------------------------------------
        s1 = PsqlSession(TEST_DSN, "e1b2_s1_c7")
        try:
            assert_s1_step_ok(s1.exec_sync("BEGIN;"), "BEGIN", "C7: S1 BEGIN")
            assert_s1_step_ok(
                s1.exec_sync(
                    "UPDATE public.payment_allocations SET amount_cents = 9500 "
                    "WHERE payment_id = 'c0009000-0000-4000-8000-000000000003';"
                ),
                "UPDATE 1",
                "C7: S1 UPDATE payment_allocations (8000 -> 9500)",
            )
            box = {}
            t2 = threading.Thread(
                target=run_async_command,
                args=(
                    TEST_DSN,
                    "e1b2_s2_c7",
                    "UPDATE public.payments SET status = 'VOIDED', void_reason = 'Estorno durante update' "
                    "WHERE id = 'c0009000-0000-4000-8000-000000000003';",
                    box,
                ),
            )
            t2.start()
            locked = wait_app_locked(TEST_DSN, "e1b2_s2_c7")
            assert_true(locked, "C7 (B1): Sessão 2 entrou em bloqueio normal de Lock ao tentar estornar durante UPDATE de rateio")
            commit_s1_and_verify(s1, "C7")
            t2.join(timeout=5)

            assert_s2_financial_rejection_no_deadlock(
                box,
                "CONCURRENT_PAYMENT_ALLOCATION_MODIFICATION",
                "C7 (B1)",
                "Estorno durante UPDATE concorrente de rateio rejeitado por regra financeira",
            )
            state_c7 = query_scalar(
                TEST_DSN,
                "SELECT py.amount_cents || ':' || py.allocations_known || ':' || py.status || ':' || "
                "(py.voided_at IS NULL) || ':' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa WHERE pa.payment_id = py.id), 0) || ':' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa JOIN public.payments p2 ON p2.id = pa.payment_id "
                "WHERE pa.passenger_day_id = 'c0008000-0000-4000-8000-000000000003' AND p2.status = 'ACTIVE'), 0) "
                "FROM public.payments py WHERE py.id = 'c0009000-0000-4000-8000-000000000003';",
            )
            assert_true(
                state_c7 == "10000:true:ACTIVE:true:9500:9500",
                f"C7 estado persistido verificado (status=ACTIVE preservado, pay_alloc=9500, day_alloc=9500 -> {state_c7})",
            )
        finally:
            s1.close()

        # -----------------------------------------------------------------
        # Cenário 8 (B1 inverso de amount_cents): Sessão 1 reduz amount_cents
        # de 10000 para 6000 (já tem 5000 alocado); Sessão 2 tenta alocar mais 5000.
        # -----------------------------------------------------------------
        s1 = PsqlSession(TEST_DSN, "e1b2_s1_c8")
        try:
            assert_s1_step_ok(s1.exec_sync("BEGIN;"), "BEGIN", "C8: S1 BEGIN")
            assert_s1_step_ok(
                s1.exec_sync(
                    "UPDATE public.payments SET amount_cents = 6000 "
                    "WHERE id = 'c0009000-0000-4000-8000-000000000002';"
                ),
                "UPDATE 1",
                "C8: S1 UPDATE payments amount_cents = 6000",
            )
            box = {}
            t2 = threading.Thread(
                target=run_async_command,
                args=(
                    TEST_DSN,
                    "e1b2_s2_c8",
                    "INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents) "
                    "VALUES ('c0009000-0000-4000-8000-000000000002', 'c0008000-0000-4000-8000-000000000004', 5000);",
                    box,
                ),
            )
            t2.start()
            locked = wait_app_locked(TEST_DSN, "e1b2_s2_c8")
            assert_true(locked, "C8 (B1 inverso amount): Sessão 2 entrou em bloqueio normal de Lock durante redução concorrente de amount_cents")
            commit_s1_and_verify(s1, "C8")
            t2.join(timeout=5)

            assert_s2_financial_rejection_no_deadlock(
                box,
                "PAYMENT_ALLOCATION_EXCEEDS_PAYMENT_AMOUNT",
                "C8 (B1 inverso amount)",
                "Rateio concorrente rejeitado contra o novo amount_cents reduzido",
            )
            state_c8 = query_scalar(
                TEST_DSN,
                "SELECT py.amount_cents || ':' || py.allocations_known || ':' || py.status || ':' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa WHERE pa.payment_id = py.id), 0) || ':' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa JOIN public.payments p2 ON p2.id = pa.payment_id "
                "WHERE pa.passenger_day_id = 'c0008000-0000-4000-8000-000000000004' AND p2.status = 'ACTIVE'), 0) "
                "FROM public.payments py WHERE py.id = 'c0009000-0000-4000-8000-000000000002';",
            )
            assert_true(
                state_c8 == "6000:true:ACTIVE:5000:0",
                f"C8 estado persistido verificado (amount=6000, pay_alloc=5000 <= 6000, PD4=0 -> {state_c8})",
            )
        finally:
            s1.close()

        # -----------------------------------------------------------------
        # Cenário 9 (B2 concorrente): Sessão 1 insere rateio (1000) para ep2 no dia 2;
        # Sessão 2 tenta cancelar ep2 concorrentemente.
        # -----------------------------------------------------------------
        s1 = PsqlSession(TEST_DSN, "e1b2_s1_c9")
        try:
            assert_s1_step_ok(s1.exec_sync("BEGIN;"), "BEGIN", "C9: S1 BEGIN")
            assert_s1_step_ok(
                s1.exec_sync(
                    "INSERT INTO public.payment_allocations (payment_id, passenger_day_id, amount_cents) "
                    "VALUES ('c0009000-0000-4000-8000-000000000002', 'c0008000-0000-4000-8000-000000000004', 1000);"
                ),
                "INSERT 0 1",
                "C9: S1 INSERT payment_allocations (1000)",
            )
            box = {}
            t2 = threading.Thread(
                target=run_async_command,
                args=(
                    TEST_DSN,
                    "e1b2_s2_c9",
                    "UPDATE public.event_passengers SET status = 'CANCELLED' "
                    "WHERE id = 'c0007000-0000-4000-8000-000000000002';",
                    box,
                ),
            )
            t2.start()
            locked = wait_app_locked(TEST_DSN, "e1b2_s2_c9")
            assert_true(locked, "C9 (B2 concorrente): UPDATE event_passengers entrou em bloqueio normal de Lock durante criação concorrente de rateio")
            commit_s1_and_verify(s1, "C9")
            t2.join(timeout=5)

            assert_s2_financial_rejection_no_deadlock(
                box,
                "PASSENGER_HAS_ACTIVE_PAYMENT_ALLOCATIONS",
                "C9 (B2 concorrente)",
                "Cancelamento concorrente de passageiro rejeitado por regra financeira",
            )
            state_c9 = query_scalar(
                TEST_DSN,
                "SELECT ep.status || ':' || ep.category || ':' || "
                "public.is_paying_passenger(ep.category, ep.birth_date_snapshot, e.start_date, e.minimum_paying_age) || ':' || "
                "py.amount_cents || ':' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa WHERE pa.payment_id = py.id), 0) || ':' || "
                "COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa JOIN public.payments p2 ON p2.id = pa.payment_id "
                "WHERE pa.passenger_day_id = 'c0008000-0000-4000-8000-000000000004' AND p2.status = 'ACTIVE'), 0) "
                "FROM public.event_passengers ep "
                "JOIN public.events e ON e.id = ep.event_id "
                "JOIN public.payments py ON py.id = 'c0009000-0000-4000-8000-000000000002' "
                "WHERE ep.id = 'c0007000-0000-4000-8000-000000000002';",
            )
            assert_true(
                state_c9 == "ACTIVE:ADULT:true:6000:6000:1000",
                f"C9 estado persistido verificado (ep2=ACTIVE/ADULT/pagante=true, P2=6000:6000, PD4=1000 -> {state_c9})",
            )
        finally:
            s1.close()

        # -----------------------------------------------------------------
        # Verificação global final de integridade financeira pós-suíte (C1..C9)
        # -----------------------------------------------------------------
        global_audit = query_scalar(
            TEST_DSN,
            """
            SELECT
                (SELECT count(*) FROM public.payments py
                  WHERE COALESCE((SELECT sum(pa.amount_cents) FROM public.payment_allocations pa WHERE pa.payment_id = py.id), 0) > py.amount_cents)
                || ':' ||
                (SELECT count(*) FROM public.payments py
                  WHERE NOT py.allocations_known
                    AND EXISTS (SELECT 1 FROM public.payment_allocations pa WHERE pa.payment_id = py.id))
                || ':' ||
                (SELECT count(*) FROM (
                    SELECT pa.passenger_day_id
                      FROM public.payment_allocations pa
                      JOIN public.payments py ON py.id = pa.payment_id
                      JOIN public.passenger_days pd ON pd.id = pa.passenger_day_id
                      JOIN public.event_days ed ON ed.id = pd.event_day_id
                      JOIN public.events e ON e.id = ed.event_id
                     WHERE py.status = 'ACTIVE'
                     GROUP BY pa.passenger_day_id, e.daily_fare_cents
                    HAVING sum(pa.amount_cents) > e.daily_fare_cents
                ) q_over_day)
                || ':' ||
                (SELECT count(*) FROM public.payments py
                  JOIN public.payment_allocations pa ON pa.payment_id = py.id
                 WHERE py.status = 'VOIDED')
                || ':' ||
                (SELECT count(*) FROM public.payment_allocations pa
                  JOIN public.payments py ON py.id = pa.payment_id
                  JOIN public.passenger_days pd ON pd.id = pa.passenger_day_id
                  JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
                  JOIN public.events e ON e.id = ep.event_id
                 WHERE py.status = 'ACTIVE'
                   AND (ep.status <> 'ACTIVE' OR NOT public.is_paying_passenger(ep.category, ep.birth_date_snapshot, e.start_date, e.minimum_paying_age)));
            """,
        )
        assert_true(
            global_audit == "0:0:0:0:0",
            f"Auditoria global pós-C1..C9 sem nenhuma violação financeira (0:0:0:0:0 -> {global_audit})",
        )

        print("ALL 9 MULTI-SESSION CONCURRENCY SCENARIOS PASSED (64 assertions).")
        return 0
    finally:
        run_sql(
            ADMIN_DSN,
            f"SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '{TEST_DB}';",
        )
        run_sql(ADMIN_DSN, f"DROP DATABASE IF EXISTS {TEST_DB};")


if __name__ == "__main__":
    sys.exit(main())
