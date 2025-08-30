#!/usr/bin/env python3
import os
import re
import shutil
import subprocess
from pathlib import Path
from strongswan_manager import StrongSwan

# -----------------------------
# .env loader
# -----------------------------
def load_env_file(env_path: Path):
    if not env_path.exists():
        return
    for raw in env_path.read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k = k.strip()
        v = v.strip().strip('"').strip("'")
        os.environ.setdefault(k, v)

ROOT = Path(__file__).resolve().parent
load_env_file(ROOT / ".env")

# -----------------------------
# log helpers
# -----------------------------
def info(msg: str):
    print(msg)

def warn(msg: str):
    print(f"[WARN] {msg}")

def err(msg: str):
    print(f"[ERROR] {msg}")

def report(res: dict, ok_msg: str = None, fail_ctx: str = None):
    rc = res.get("return_code", 1)
    out = (res.get("output") or "").splitlines()
    tail = (out[-1] if out else "").strip()
    if rc == 0:
        if ok_msg:
            print(ok_msg)
    else:
        err(f"{fail_ctx or 'command failed'} (exit={rc}): {tail}")

# -----------------------------
# Benchmark setup
# -----------------------------
certificates = ["dilithium3", "falcon1024",]
base_proposal = "aes256-sha256"
kem_proposals = ["ke1_kyber3-x25519"]

# "delay" + ping + "packetloss(x0.1)"
# (ex) 100ping30 = 100delay + 3% packetloss"
modes = [
     "0ping0", 
     #"0ping1", "0ping5", "0ping10", "0ping30", "0ping50",
     #"20ping0", "20ping1","20ping5","20ping10","20ping30", "20ping50",
     #"50ping0", "50ping1", "50ping5", "50ping10", "50ping30", "50ping50",
     #"100ping0", "100ping1", "100ping5", "100ping10", "100ping30", "100ping100",
]
iterations = 1

# -----------------------------
# Environmental PATH setting
# -----------------------------
CAROL = os.getenv("CAROL_CONTAINER", "carol")
MOON  = os.getenv("MOON_CONTAINER",  "moon")

CAROL_CONF_PATH   = os.getenv("CAROL_CONF_PATH")
MOON_CONF_PATH    = os.getenv("MOON_CONF_PATH")
CERTIFICATES_PATH = os.getenv("CERTIFICATES_PATH")

CAROL_RELOAD = os.getenv("CAROL_RELOAD_SCRIPT", "./shell_scripts/reload_charon.sh")
MOON_RELOAD  = os.getenv("MOON_RELOAD_SCRIPT",  "./shell_scripts/reload_charon.sh")
CAROL_BENCH  = os.getenv("CAROL_BENCHMARK_SCRIPT", "./shell_scripts/benchmark.sh")

REQUIRED_VARS = {
    "CAROL_CONF_PATH": CAROL_CONF_PATH,
    "MOON_CONF_PATH": MOON_CONF_PATH,
    "CERTIFICATES_PATH": CERTIFICATES_PATH,
}
missing = [k for k, v in REQUIRED_VARS.items() if not v]
if missing:
    raise SystemExit(f"Missing env vars in .env: {', '.join(missing)}")

CAROL_CONF_PATH   = str(Path(CAROL_CONF_PATH).resolve())
MOON_CONF_PATH    = str(Path(MOON_CONF_PATH).resolve())
CERTIFICATES_PATH = str(Path(CERTIFICATES_PATH).resolve())
CAROL_RELOAD      = str(Path(CAROL_RELOAD).resolve())
MOON_RELOAD       = str(Path(MOON_RELOAD).resolve())
CAROL_BENCH       = str(Path(CAROL_BENCH).resolve())

# -----------------------------
# Utility
# -----------------------------
def sh(cmd: list[str]) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True)

def require_cmd(cmd_name: str):
    if shutil.which(cmd_name) is None:
        raise SystemExit(f"Required command not found: {cmd_name}")

def docker_exec(container: str, *args: str) -> subprocess.CompletedProcess:
    return sh(["docker", "exec", container, *args])

def docker_exec_bash(container: str, script: str) -> subprocess.CompletedProcess:
    return sh(["docker", "exec", container, "bash", "-lc", script])

def docker_cp(src: str, dst: str) -> subprocess.CompletedProcess:
    return sh(["docker", "cp", src, dst])

def container_exists(container: str) -> bool:
    r = sh(["docker", "ps", "-a", "--format", "{{.Names}}"])
    return container in (r.stdout or "").splitlines()

def container_running(container: str) -> bool:
    r = sh(["docker", "ps", "--format", "{{.Names}}"])
    return container in (r.stdout or "").splitlines()

class DockerGuest:
    def __init__(self, container: str):
        self.container = container

    def ensure_dirs(self, *dirs: str):
        for d in dirs:
            if d:
                docker_exec_bash(self.container, f"mkdir -p {d}")

    def copy_file_from_host_to_guest(self, host_path, guest_path):
        self.ensure_dirs(os.path.dirname(guest_path))
        r = docker_cp(host_path, f"{self.container}:{guest_path}")
        out = (r.stdout or r.stderr or "").strip()
        return {"return_code": r.returncode, "output": out}

    def run_program_in_guest(self, program_path, program_arguments=None, **_):
        guest_path = program_path
        if Path(program_path).exists():
            bn = Path(program_path).name
            guest_path = f"/tmp/{bn}"
            cp_res = self.copy_file_from_host_to_guest(program_path, guest_path)
            report(cp_res, fail_ctx=f"{self.container}: copy {program_path} -> {guest_path}")
            docker_exec(self.container, "chmod", "+x", guest_path)
        args = " ".join(map(str, program_arguments or []))
        r = docker_exec_bash(self.container, f"{guest_path} {args}")
        out = (r.stdout or r.stderr or "").strip()
        return {"return_code": r.returncode, "output": out}
    
    def run_program_in_guest_stream(self, program_path, program_arguments=None):
        guest_path = program_path
        if Path(program_path).exists():
            bn = Path(program_path).name
            guest_path = f"/tmp/{bn}"
            cp_res = self.copy_file_from_host_to_guest(program_path, guest_path)
            report(cp_res, fail_ctx=f"{self.container}: copy {program_path} -> {guest_path}")
            docker_exec(self.container, "chmod", "+x", guest_path)

        args = " ".join(map(str, program_arguments or []))
        cmd = ["docker", "exec", self.container, "bash", "-lc", f"stdbuf -oL -eL {guest_path} {args}"]
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
        for line in proc.stdout:
            if line.startswith("[PROGRESS]") or line.startswith("Wrote "):
                print(line, end="")
        rc = proc.wait()
        return {"return_code": rc, "output": ""}

# -----------------------------
# StrongSwan
# -----------------------------
strongswan = StrongSwan(CAROL_CONF_PATH, MOON_CONF_PATH)

# -----------------------------
# Netem / charon / swanctl Helpers
# -----------------------------
def parse_mode(mode: str):
    """
    '<delay>ping<loss_tenths>' or '<delay>ping<loss_tenths>pl' form.
    loss_tenths is 1/10th of the percentage (integer).
    return: (delay_ms:int, loss_pct:float)
    """
    m = re.fullmatch(r'(\d+)ping(\d+)(?:pl)?', mode)
    if not m:
        raise ValueError(f"Invalid mode format: {mode}  (ex: '50ping5' == 0.5%)")
    delay_ms = int(m.group(1))
    loss_tenths = int(m.group(2))
    loss_pct = loss_tenths / 10.0
    return delay_ms, loss_pct

def _fmt_loss(loss_pct: float) -> str:
    s = f"{loss_pct:.1f}".rstrip('0').rstrip('.')
    return f"{s}%"

def apply_netem(container: str, delay_ms: int, loss_pct: float):
    """Apply tc netem (automatic detection of default gateway interface). NEED NET_ADMIN FOR CONTAINER."""
    script = f'''
    set -e
    IF=$(ip -o -4 route show default | awk '{{print $5}}')
    [ -z "$IF" ] && IF=eth0
    tc qdisc replace dev "$IF" root netem delay {delay_ms}ms loss {_fmt_loss(loss_pct)}
    tc -s qdisc show dev "$IF" >/dev/null 2>&1 || true
    '''
    docker_exec_bash(container, script)
    chk = docker_exec_bash(container, 'IF=$(ip -o -4 route show default | awk \'{print $5}\'); [ -z "$IF" ] && IF=eth0; tc qdisc show dev "$IF" | grep -q netem; echo $?')
    if chk.stdout.strip() != "0":
        warn(f"tc/netem not applied on {container}. Run container with --cap-add=NET_ADMIN (or --privileged).")

def clear_netem(container: str):
    docker_exec_bash(container, 'IF=$(ip -o -4 route show default | awk \'{print $5}\'); [ -z "$IF" ] && IF=eth0; tc qdisc del dev "$IF" root >/dev/null 2>&1 || true')

def start_charon(container: str):
    """If there is no charon daemon, manoeuvre (supports multiple paths)"""
    script = r'''
    if pgrep charon >/dev/null 2>&1; then
    exit 0
    fi
    if [ -x /charon ]; then
    /charon >/dev/null 2>&1 &
    sleep 1
    exit 0
    fi
    if command -v charon >/dev/null 2>&1; then
    charon >/dev/null 2>&1 &
    sleep 1
    exit 0
    fi
    if [ -x /usr/libexec/ipsec/charon ]; then
    /usr/libexec/ipsec/charon >/dev/null 2>&1 &
    sleep 1
    exit 0
    fi
    exit 0
    '''
    docker_exec_bash(container, script)

def reload_swanctl(container: str):
    """Strongwan.conf/swanctl.conf Reflected. charon manoeuvre if necessary."""
    start_charon(container)
    docker_exec_bash(container, "swanctl --reload-settings || true; swanctl --load-all || true; swanctl --list-conns || true")

# -----------------------------
# check
# -----------------------------
require_cmd("docker")
for name in (CAROL, MOON):
    if not container_exists(name):
        raise SystemExit(f"Container not found: {name}")
    if not container_running(name):
        raise SystemExit(f"Container not running: {name}")

def assert_swanctl(container: str):
    r = docker_exec_bash(container, "command -v swanctl || true")
    if r.stdout.strip() == "":
        raise SystemExit(f"[{container}] swanctl not found. Is strongSwan installed?")

for c in (CAROL, MOON):
    assert_swanctl(c)

carol = DockerGuest(CAROL)
moon  = DockerGuest(MOON)

# -----------------------------
# main loop
# -----------------------------
log_names: list[str] = []

# Initialization
for name in [CAROL, MOON]:
    info(f"[init] cleaning /root/measurements in {name}")
    docker_exec(name, "rm", "-rf", "/root/measurements")
    docker_exec(name, "mkdir", "-p", "/root/measurements")

for mode in modes:
    delay_ms, loss_pct = parse_mode(mode)
    info(f"[netem] Applying delay={delay_ms}ms loss={_fmt_loss(loss_pct)} for mode={mode}")
    for cont in [CAROL, MOON]:
        clear_netem(cont)
        apply_netem(cont, delay_ms, loss_pct)

    for cert in certificates:
        info(f"[cert] applying {cert}")
        cert_dir = Path(CERTIFICATES_PATH) / cert
        required_files = [
            cert_dir / "carolCert.pem",
            cert_dir / "carolKey.pem",
            cert_dir / "moonCert.pem",
            cert_dir / "moonKey.pem",
            cert_dir / "caCert.pem",
        ]
        for f in required_files:
            if not f.exists():
                raise SystemExit(f"Missing certificate file: {f}")

        # carol Distribute Cert
        for src, dst in [
            (cert_dir / "carolCert.pem", "/etc/swanctl/x509/carolCert.pem"),
            (cert_dir / "carolKey.pem",  "/etc/swanctl/pkcs8/carolKey.pem"),
            (cert_dir / "caCert.pem",    "/etc/swanctl/x509ca/caCert.pem"),
        ]:
            res = carol.copy_file_from_host_to_guest(str(src), dst)
            report(res, fail_ctx=f"{CAROL}: copy {Path(src).name} -> {dst}")
        docker_exec_bash(CAROL, "chmod 600 /etc/swanctl/pkcs8/carolKey.pem || true")

        # moon Distribute Cert
        for src, dst in [
            (cert_dir / "moonCert.pem", "/etc/swanctl/x509/moonCert.pem"),
            (cert_dir / "moonKey.pem",  "/etc/swanctl/pkcs8/moonKey.pem"),
            (cert_dir / "caCert.pem",   "/etc/swanctl/x509ca/caCert.pem"),
        ]:
            res = moon.copy_file_from_host_to_guest(str(src), dst)
            report(res, fail_ctx=f"{MOON}: copy {Path(src).name} -> {dst}")
        docker_exec_bash(MOON, "chmod 600 /etc/swanctl/pkcs8/moonKey.pem || true")

        for kem in kem_proposals:
            proposals = f"{base_proposal}-{kem}"
            info(f"[proposals] {proposals}")

            # local swanctl.conf fix -> Distribute
            strongswan.update_proposals(proposals)
            report(
                carol.copy_file_from_host_to_guest(CAROL_CONF_PATH, "/etc/swanctl/swanctl.conf"),
                fail_ctx=f"{CAROL}: deploy swanctl.conf"
            )
            report(
                moon.copy_file_from_host_to_guest(MOON_CONF_PATH, "/etc/swanctl/swanctl.conf"),
                fail_ctx=f"{MOON}: deploy swanctl.conf"
            )

            # reload
            if Path(CAROL_RELOAD).exists():
                report(carol.run_program_in_guest(CAROL_RELOAD), fail_ctx=f"{CAROL}: reload script")
            else:
                reload_swanctl(CAROL)

            if Path(MOON_RELOAD).exists():
                report(moon.run_program_in_guest(MOON_RELOAD), fail_ctx=f"{MOON}: reload script")
            else:
                reload_swanctl(MOON)

            docker_exec_bash(CAROL, "sleep 0.5")
            docker_exec_bash(MOON,  "sleep 0.5")

            # benchmark exe
            if Path(CAROL_BENCH).exists():
                res = carol.run_program_in_guest_stream(
                    CAROL_BENCH,
                    program_arguments=[cert, kem, mode, str(iterations)]
                )
                if res["return_code"] != 0:
                    err(f"{CAROL}: benchmark {cert}-{kem}-{mode} exited with {res['return_code']}")
            else:
                info("[INFO] No benchmark script provided; skipping active benchmark run.")

            tag = f"{cert}_{kem}_{mode}"
            log_names.append(tag)

            # Collect results
            host_data_dir = ROOT / "data"
            host_data_dir.mkdir(parents=True, exist_ok=True)
            cp = sh(["docker", "cp", f"{CAROL}:/root/measurements/.", str(host_data_dir)])
            if cp.returncode != 0:
                warn(f"copy results failed: {(cp.stderr or '').strip()}")

            # finish
            info(f"[DEBUG] {tag} done")

# netem clear
for cont in [CAROL, MOON]:
    clear_netem(cont)

print(log_names)
print("Complete")
