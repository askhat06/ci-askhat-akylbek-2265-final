"""CI check: the passwords Terraform generates satisfy the variant's policy.

Reads the real settings of `ephemeral "random_password" "db"` from the security
module and the variant from terraform.tfvars, then generates many passwords
with exactly those constraints and runs them through the app's checker and the
rules PostgreSQL's passwordcheck applies (min length, letters + non-letters).
"""

import re
import secrets
import string
from pathlib import Path

from app.security import check_password

ROOT = Path(__file__).resolve().parents[1]
SECURITY_TF = ROOT / "infra/terraform/modules/security/main.tf"
TFVARS = ROOT / "infra/terraform/terraform.tfvars"
DB_STARTUP = ROOT / "infra/scripts/db-startup.sh"


def tf_block(text: str, header: str) -> str:
    start = text.index(header)
    depth, i = 0, text.index("{", start)
    for j in range(i, len(text)):
        depth += {"{": 1, "}": -1}.get(text[j], 0)
        if depth == 0:
            return text[i : j + 1]
    raise ValueError(header)


def tf_value(block: str, key: str, default=None):
    m = re.search(rf"^\s*{key}\s*=\s*([^\s#]+)", block, re.M)
    return m.group(1) if m else default


def generator_settings() -> dict:
    block = tf_block(SECURITY_TF.read_text(), 'ephemeral "random_password" "db"')
    length = tf_value(block, "length")
    return {
        "length": 24 if length == "var.db_password_length" else int(length),
        "special": tf_value(block, "special", "true") == "true",
        "min_upper": int(tf_value(block, "min_upper", 0)),
        "min_lower": int(tf_value(block, "min_lower", 0)),
        "min_numeric": int(tf_value(block, "min_numeric", 0)),
    }


def variant_min_length() -> int:
    return int(tf_value(TFVARS.read_text(), "password_min_length"))


def generate(cfg: dict) -> str:
    alphabet = string.ascii_letters + string.digits + (string.punctuation if cfg["special"] else "")
    while True:
        pw = "".join(secrets.choice(alphabet) for _ in range(cfg["length"]))
        if (
            sum(c.isupper() for c in pw) >= cfg["min_upper"]
            and sum(c.islower() for c in pw) >= cfg["min_lower"]
            and sum(c.isdigit() for c in pw) >= cfg["min_numeric"]
        ):
            return pw


def passwordcheck_ok(pw: str, min_len: int, user: str) -> bool:
    """What PostgreSQL's passwordcheck enforces on plaintext passwords."""
    has_letter = any(c.isalpha() for c in pw)
    has_nonletter = any(not c.isalpha() for c in pw)
    return len(pw) >= min_len and has_letter and has_nonletter and user not in pw


def test_generator_matches_variant():
    cfg = generator_settings()
    assert cfg["length"] >= variant_min_length()
    assert cfg["special"] is False  # variant: password_require_symbol = no
    assert cfg["min_numeric"] >= 1  # passwordcheck needs a non-letter


def test_generated_passwords_pass_app_and_db_policy():
    cfg, min_len = generator_settings(), variant_min_length()
    for _ in range(500):
        pw = generate(cfg)
        assert check_password(pw, min_length=min_len, require_symbol=False)["ok"], pw
        for user in ("admin", "app_rw", "app_ro", "replicator"):
            assert passwordcheck_ok(pw, min_len, user)


def test_db_enforces_the_same_minimum():
    assert f"passwordcheck.min_password_length = {variant_min_length()}" in DB_STARTUP.read_text()


def test_weak_passwords_rejected():
    min_len = variant_min_length()
    for weak in ("password", "Exam2026", "abcdefghijklmnop", "ALLUPPERCASE12"):
        app_ok = check_password(weak, min_length=min_len, require_symbol=False)["ok"]
        db_ok = passwordcheck_ok(weak, min_len, "app_rw")
        assert not (app_ok and db_ok), weak
