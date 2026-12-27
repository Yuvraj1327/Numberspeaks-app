"""
Exempted IDs: the users an admin has exempted from the RM bonus, from customer reports, or both.

The one source of truth is `rm_exemptions` (a row = exempt now); the history is the append-only `rm_audit_log`.

What an exemption does:
* ANY type hides the user from the RM Report (table, totals, CSV, ledger, review list, Transferable Bonus).
* 'customer_report' / 'both' also make the user ineligible for customer reports: ask
  `customer_report_ineligible()` before addressing one to a user.

What it never does: change, recalculate or delete anything. The surplus ledger and every bonus figure are
computed exactly as without it, so removing an exemption brings the user back with their history intact.
"""

from typing import Dict, List, Optional, Set

from fastapi import HTTPException, status
from supabase import Client

from app.schemas.rm_exemption import Exemption, ExemptionEvent
from app.services.carry_forward_service import ist_now, to_ist_iso
from app.services.reports_service import fetch_all, is_valid_uuid
from app.services.surplus_extractor import normalize_username

TABLE = "rm_exemptions"
EVENTS = {"exemption_added": "added", "exemption_changed": "changed", "exemption_removed": "removed"}
BONUS_EXEMPT_TYPES = ("bonus", "both")
NO_CUSTOMER_REPORT_TYPES = ("customer_report", "both")


def _rows(db: Client, owner_id: str) -> List[dict]:
    return fetch_all(
        lambda a, b: db.table(TABLE).select("*").eq("owner_id", owner_id).order("id").range(a, b).execute()
    )


def _users(db: Client, owner_id: str) -> Dict[str, str]:
    rows = fetch_all(
        lambda a, b: db.table("users").select("id, name").eq("owner_id", owner_id).order("id").range(a, b).execute()
    )
    return {u["id"]: u.get("name") or "" for u in rows}


def exempt_user_ids(db: Client, owner_id: str) -> Set[str]:
    """Every exempted user, whatever the type: none of them is shown in the RM Report."""
    return {r["user_id"] for r in _rows(db, owner_id)}


def customer_report_ineligible(db: Client, owner_id: str) -> Set[str]:
    """Users who must not receive a customer report."""
    return {r["user_id"] for r in _rows(db, owner_id) if r["exemption_type"] in NO_CUSTOMER_REPORT_TYPES}


def bonus_exempt_ids(db: Client, owner_id: str) -> Set[str]:
    """Users who cannot be approved for a Default Bonus and never appear in the Transferable Bonus."""
    return {r["user_id"] for r in _rows(db, owner_id) if r["exemption_type"] in BONUS_EXEMPT_TYPES}


def bonus_exempt_since(db: Client, owner_id: str) -> Dict[str, str]:
    """user_id -> the date (Asia/Kolkata, YYYY-MM-DD) from which the user is Bonus Exempt."""
    out = {}
    for r in _rows(db, owner_id):
        if r["exemption_type"] in BONUS_EXEMPT_TYPES:
            out[r["user_id"]] = (to_ist_iso(r.get("bonus_exempt_since") or r.get("created_at")) or "")[:10]
    return out


def _to_model(row: dict, username: str) -> Exemption:
    kind = row["exemption_type"]
    return Exemption(
        user_id=row["user_id"], username=username, exemption_type=kind,
        bonus_exempt=kind in BONUS_EXEMPT_TYPES, customer_report_eligible=kind not in NO_CUSTOMER_REPORT_TYPES,
        reason=row.get("reason"), created_at=to_ist_iso(row.get("created_at")), updated_at=to_ist_iso(row.get("updated_at")),
    )


def _matches(name: str, query: Optional[str]) -> bool:
    """Search inside the exempted list: part of the ID, ignoring case and spaces. It never merges two IDs."""
    return not query or normalize_username(query) in normalize_username(name)


def list_exemptions(db: Client, owner_id: str, query: Optional[str] = None) -> List[Exemption]:
    names = _users(db, owner_id)
    out = [_to_model(r, names.get(r["user_id"], "")) for r in _rows(db, owner_id)]
    return sorted((e for e in out if _matches(e.username, query)), key=lambda e: (e.username.casefold(), e.user_id))


def history(db: Client, owner_id: str, query: Optional[str] = None) -> List[ExemptionEvent]:
    """Every addition, change and removal, newest first."""
    rows = fetch_all(
        lambda a, b: db.table("rm_audit_log").select("*").eq("owner_id", owner_id).in_("event", list(EVENTS))
        .order("id").range(a, b).execute()
    )
    out = []
    for r in sorted(rows, key=lambda r: r.get("created_at") or "", reverse=True):
        d = r.get("details") or {}
        if not _matches(d.get("username") or "", query):
            continue
        out.append(ExemptionEvent(
            action=EVENTS[r["event"]], user_id=r["user_id"], username=d.get("username") or "", old_type=d.get("old"),
            new_type=d.get("new"), reason=d.get("reason"), admin_id=d.get("admin_id") or owner_id,
            at=to_ist_iso(r.get("created_at")),
        ))
    return out


def _resolve(db: Client, owner_id: str, username: str) -> tuple:
    """(user_id, name) of the ONE user with exactly this ID (the app's matching rule: case and spaces only)."""
    wanted = normalize_username(username)
    found = [(uid, name) for uid, name in _users(db, owner_id).items() if wanted and normalize_username(name) == wanted]
    if len(found) > 1:
        found = [f for f in found if f[1] == username.strip()] or found
    if not found:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,  # the app shows this message
                            detail=f"No user with exactly the ID '{username.strip()}'. Check the spelling.")
    if len(found) > 1:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT,
                            detail="More than one user has this ID. Type it exactly as it is shown in Casino Users.")
    return found[0]


def _existing(db: Client, owner_id: str, user_id: str) -> Optional[dict]:
    return next((r for r in _rows(db, owner_id) if r["user_id"] == user_id), None)


def _required(db: Client, owner_id: str, user_id: str) -> dict:
    row = _existing(db, owner_id, user_id) if is_valid_uuid(user_id) else None
    if row is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="This user is not in the exempted list.")
    return row


def _record(db: Client, owner_id: str, event: str, user_id: str, username: str, old: Optional[str],
            new: Optional[str], reason: Optional[str]) -> None:
    from app.services.rm_surplus_service import audit  # local: that module imports this one

    audit(db, owner_id, event, user_id=user_id, details={
        "username": username, "old": old, "new": new, "reason": reason, "admin_id": owner_id,
    })


def _clean(reason: Optional[str]) -> Optional[str]:
    return (reason or "").strip() or None


def add(db: Client, owner_id: str, username: str, exemption_type: str, reason: Optional[str]) -> Exemption:
    user_id, name = _resolve(db, owner_id, username)
    duplicate = HTTPException(status_code=status.HTTP_409_CONFLICT,
                              detail=f"{name} is already in the exempted list. Change its type there.")
    if _existing(db, owner_id, user_id):
        raise duplicate
    now = ist_now().isoformat()
    try:
        row = db.table(TABLE).insert({
            "owner_id": owner_id, "user_id": user_id, "exemption_type": exemption_type, "reason": _clean(reason),
            "created_at": now, "updated_at": now,
            "bonus_exempt_since": now if exemption_type in BONUS_EXEMPT_TYPES else None,
        }).execute().data[0]
    except Exception as exc:  # noqa: BLE001 - two requests at once: the unique constraint decides
        if _existing(db, owner_id, user_id):
            raise duplicate from exc
        raise
    _record(db, owner_id, "exemption_added", user_id, name, None, exemption_type, _clean(reason))
    return _to_model(row, name)


def change(db: Client, owner_id: str, user_id: str, exemption_type: str, reason: Optional[str]) -> Exemption:
    row = _required(db, owner_id, user_id)
    name = _users(db, owner_id).get(user_id, "")
    if row["exemption_type"] == exemption_type:  # nothing changes, nothing is recorded
        return _to_model(row, name)
    now = ist_now().isoformat()
    since = None
    if exemption_type in BONUS_EXEMPT_TYPES:  # staying Bonus Exempt keeps the original date
        was = row["exemption_type"] in BONUS_EXEMPT_TYPES
        since = (row.get("bonus_exempt_since") or row.get("created_at")) if was else now
    values = {"exemption_type": exemption_type, "reason": _clean(reason), "updated_at": now, "bonus_exempt_since": since}
    db.table(TABLE).update(values).eq("owner_id", owner_id).eq("id", row["id"]).execute()
    _record(db, owner_id, "exemption_changed", user_id, name, row["exemption_type"], exemption_type, _clean(reason))
    return _to_model({**row, **values}, name)


def remove(db: Client, owner_id: str, user_id: str, reason: Optional[str]) -> None:
    row = _required(db, owner_id, user_id)
    name = _users(db, owner_id).get(user_id, "")
    db.table(TABLE).delete().eq("owner_id", owner_id).eq("id", row["id"]).execute()
    _record(db, owner_id, "exemption_removed", user_id, name, row["exemption_type"], None, _clean(reason))
