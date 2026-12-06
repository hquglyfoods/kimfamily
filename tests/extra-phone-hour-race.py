"""Hold the first parent's row lock and exercise a second PostgreSQL session."""
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from time import monotonic, sleep

ROOT = Path(__file__).resolve().parent
BIN = Path(os.environ.get("TEC25_PG_BIN", "/usr/lib/postgresql/17/bin"))


def run(argv, **kwargs):
    return subprocess.run(argv, check=True, text=True, timeout=20, **kwargs)


def main():
    with TemporaryDirectory(prefix="extra-phone-race-", dir="/tmp") as folder:
        data = Path(folder) / "pg"
        run([BIN / "initdb", "-D", data, "-A", "trust", "--no-locale"], capture_output=True)
        pg_ctl = [BIN / "pg_ctl", "-D", data, "-w"]
        # A private Unix socket and disabled TCP ensure all activity stays local.
        run([*pg_ctl, "-l", Path(folder) / "server.log", "-o", f"-h '' -k {folder}", "start"], capture_output=True)
        try:
            race(folder)
        finally:
            run([*pg_ctl, "-m", "immediate", "stop"], capture_output=True)


def race(folder):
    psql = ["psql", "-X", "-v", "ON_ERROR_STOP=1", "-h", folder, "-d", "postgres", "-Atq"]
    run(psql + ["-f", "shop-fixture.sql", "-f", "../sql/fam_extra_phone_hours.sql"], cwd=ROOT, capture_output=True)
    kid = "00000000-0000-0000-0000-000000000001"
    mom = "00000000-0000-0000-0000-000000000004"
    dad = "00000000-0000-0000-0000-000000000005"
    day = "2026-12-05"

    def query(sql):
        return run(psql + ["-c", sql], capture_output=True).stdout.strip()

    request_id = query(f"""
        insert into fam_users values ('{dad}','dad',null);
        insert into fam_extra_phone_hours(child_id,day_date,requested_by)
        values ('{kid}','{day}','{kid}') returning id;
    """)

    def approve(parent):
        return f"""update fam_extra_phone_hours set status='approved',approved_by='{parent}'
                   where id='{request_id}' and status='pending' returning approved_by;"""

    with subprocess.Popen(psql, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as first:
        first.stdin.write(f"begin;\n{approve(mom)}\n")
        first.stdin.flush()
        try:
            assert first.stdout.readline().strip() == mom
            with subprocess.Popen(
                psql + ["-c", f"set application_name='extra-hour-second-parent'; {approve(dad)}"],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            ) as second:
                try:
                    deadline = monotonic() + 5
                    while query("""select wait_event_type from pg_stat_activity
                                  where application_name='extra-hour-second-parent'
                                  and state='active'""") != "Lock":
                        assert monotonic() < deadline, "Second parent never waited on row lock"
                        sleep(0.05)
                    first.stdin.write("commit;\n\\q\n")
                    first.stdin.flush()
                    assert first.wait(timeout=5) == 0
                    out, err = second.communicate(timeout=5)
                    assert second.returncode == 0, err
                    assert not out.strip(), "Second parent unexpectedly updated a row"
                finally:
                    if second.poll() is None:
                        second.kill()
        finally:
            if first.poll() is None:
                first.kill()

    assert query(f"""select count(*)=1 and bool_and(approved_by='{mom}' and approved_at is not null)
                     from fam_extra_phone_hours where child_id='{kid}' and day_date='{day}'
                     and status='approved'""") == "t"
    print("PostgreSQL concurrent approval: 1 passed, 0 failed")


if __name__ == "__main__":
    main()
