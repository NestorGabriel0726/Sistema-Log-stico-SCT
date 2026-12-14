"""Build narrative SECURITY DEFINER audit from disposable DB inventory."""
from __future__ import annotations

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "docs" / "r612-security-definer-audit.md"
SQL = ROOT / "supabase" / "ci" / "r612_security_definer_inventory.sql"


def _docker_db() -> str:
    proc = subprocess.run(
        ["docker", "ps", "--filter", "publish=54322", "--format", "{{.Names}}"],
        capture_output=True,
        text=True,
        timeout=30,
    )
    name = (proc.stdout or "").strip().splitlines()[0] if proc.returncode == 0 else ""
    if not name:
        sys.exit("NO_DISPOSABLE_DB_54322")
    return name


def _inventory(name: str) -> list[str]:
    proc = subprocess.run(
        [
            "docker",
            "exec",
            "-i",
            name,
            "psql",
            "-U",
            "supabase_admin",
            "-d",
            "postgres",
            "-v",
            "ON_ERROR_STOP=1",
            "-Atf",
            "-",
        ],
        input=SQL.read_text(encoding="utf-8"),
        capture_output=True,
        text=True,
        timeout=120,
    )
    if proc.returncode != 0:
        sys.exit(proc.stderr[:500])
    lines = [ln for ln in proc.stdout.splitlines() if ln and "|" in ln and not ln.endswith("_executable")]
    return lines


def _classify(schema: str, name: str) -> str:
    if schema != "public":
        return "internal/support"
    if name.startswith("is_") or name.startswith("has_"):
        return "authorization predicate"
    if "invitation" in name or "peek" in name:
        return "controlled public peek / invite"
    if "snapshot" in name or "financial" in name:
        return "financial isolation"
    if "receipt" in name or "storage" in name:
        return "storage fence"
    return "domain RPC / mutation"


def main() -> None:
    rows = _inventory(_docker_db())
    public_rows = [r for r in rows if r.startswith("public|")]
    if len(public_rows) != 77:
        sys.exit(f"R612 historical public function inventory drift: {len(public_rows)} != 77")
    m84_names = {
        "sct_reject_revoked_session",
        "sct_session_is_live",
        "session_is_live",
    }
    parts = [
        "# R6.12 — Auditoria SECURITY DEFINER (descartável 83/83)\n",
        f"\nFunções executáveis por `authenticated` em `public`: **{len(public_rows)}**.\n",
        "Insumo bruto: `docs/r612-security-definer-audit.csv`.\n",
        "\nTriagem automatizada, não homologação individual. Dependências de catálogo não abrangem todas as referências PL/pgSQL ou SQL dinâmico.\n",
        "\n## Funções históricas (`public`)\n",
        "\n| Função | Finalidade | Owner | ACL / escopo | search_path | Dependências | Riscos |\n",
        "|--------|------------|-------|--------------|-------------|--------------|--------|\n",
    ]
    for row in public_rows:
        cols = row.split("|")
        if len(cols) < 8:
            continue
        schema, name = cols[0], cols[1]
        args = cols[2]
        owner = cols[3]
        acl = cols[5] or "ACL padrão (revisar privilégios efetivos)"
        deps = cols[6] or "—"
        sp_note = "vazio explícito" if cols[7] == "t" else "revisar definição"
        purpose = _classify(schema, name)
        risk = "baixo" if name.startswith("is_") or name.startswith("has_") else "médio — RPC mutável"
        if "peek" in name or "invitation" in name:
            risk = "médio — superfície pública controlada"
        if "snapshot" in name or "financial" in name:
            risk = "alto — dados financeiros"
        if name in m84_names:
            continue
        parts.append(
            f"| `{name}({args})` | {purpose} | {owner} | {acl} | {sp_note} | {deps} | {risk} |\n"
        )
    parts.append("\n## Candidata M84 (separado)\n\n")
    parts.append(
        "- `sct_reject_revoked_session()` — gate `pgrst.db_pre_request`; revoga sessão Auth; isenta anon/service_role.\n"
    )
    parts.append(
        "- `sct_session_is_live()` / `sct_session_private.session_is_live()` — validação de sessão+bannimento; ACL restrita.\n"
    )
    parts.append(
        "- `can_access_receipt_storage_path` — CREATE OR REPLACE com checagem de sessão viva; OID preservado.\n"
    )
    OUT.write_text("".join(parts), encoding="utf-8")
    print(f"Wrote {OUT} ({len(public_rows)} public functions)")


if __name__ == "__main__":
    main()