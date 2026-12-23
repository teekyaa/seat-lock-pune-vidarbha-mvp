"""Nobody may lock someone else out of signing in by abusing the code form with their number."""
import pytest
from django.core.cache import cache
from rest_framework.test import APIClient

from apps.accounts.models import OTPAbuseFlag

pytestmark = pytest.mark.django_db
VICTIM = "9876543210"
HOME, ATTACKER = "198.51.100.7", "192.0.2.66"


@pytest.fixture(autouse=True)
def setup(settings):
    cache.clear()
    settings.OTP_DEBUG_ECHO = True


def ask(ip, phone=VICTIM):
    return APIClient().post("/api/v1/auth/otp/request", {"phone": phone}, format="json", REMOTE_ADDR=ip)


def verify(ip, sent, code=None):
    return APIClient().post("/api/v1/auth/otp/verify", {
        "phone": VICTIM, "code": code or sent.data["debug_code"], "request_id": sent.data.get("request_id"),
    }, format="json", REMOTE_ADDR=ip)


def wrong(sent):
    return "000000" if sent.data["debug_code"] != "000000" else "111111"


def test_hammering_a_number_blocks_the_attacker_not_the_owner(policy):
    for _ in range(12):
        last = ask(ATTACKER)
    assert last.status_code == 429 and last.data["code"] == "otp_blocked"
    sent = ask(HOME)
    assert sent.status_code == 200  # the owner is not even asked to wait
    assert verify(HOME, sent).status_code == 200


def test_attacker_request_does_not_cancel_the_owners_code(policy):
    sent = ask(HOME)
    assert ask(ATTACKER).status_code == 200
    assert verify(HOME, sent).status_code == 200


def test_attacker_guesses_do_not_use_up_the_owners_tries(policy):
    sent = ask(HOME)
    theirs = ask(ATTACKER)
    for _ in range(6):
        assert verify(ATTACKER, theirs, wrong(theirs)).status_code == 400
    assert verify(HOME, sent).status_code == 200


def test_a_code_only_works_with_the_request_that_sent_it(policy):
    """Knowing the number is not enough to spend someone's tries."""
    sent = ask(HOME)
    for request_id in (None, "", "not-an-id", "00000000-0000-4000-8000-000000000000"):
        r = APIClient().post("/api/v1/auth/otp/verify", {
            "phone": VICTIM, "code": sent.data["debug_code"], "request_id": request_id}, format="json")
        assert r.status_code == 400 and r.data["code"] == "otp_expired"
    assert verify(HOME, sent).status_code == 200


def test_repeat_attack_never_blocks_the_number_itself(policy, settings):
    settings.OTP_SENDS_PER_PHONE_HOUR = 2
    for n in range(8):  # many networks at once
        last = ask(f"192.0.2.{n + 1}")
    assert last.status_code == 429 and last.data["code"] == "phone_busy"
    assert "IST" in last.data["detail"] and last.data["retry_after"] <= 3600
    flag = OTPAbuseFlag.objects.get(kind="phone", value="+91" + VICTIM)
    assert flag.blocked_until is None and flag.total_hits == 6  # flagged for staff, never auto-blocked


def test_the_hourly_limit_on_a_number_clears_within_the_hour(policy, settings, clock):
    settings.OTP_SENDS_PER_PHONE_HOUR = 1
    assert ask(ATTACKER).status_code == 200
    r = ask(HOME)
    assert r.data["code"] == "phone_busy"
    clock.advance(seconds=r.data["retry_after"])
    assert ask(HOME).status_code == 200


def test_people_sharing_the_attackers_network_can_still_sign_in(policy):
    for _ in range(9):
        ask(ATTACKER)
    assert ask(ATTACKER, phone="9876500001").status_code == 200
