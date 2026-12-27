"""
Exempted IDs.

    GET    /rm-exemptions             the current list (?q= searches it)
    GET    /rm-exemptions/history     every addition, change and removal (?q=)
    POST   /rm-exemptions             add one user ID
    PUT    /rm-exemptions/{user_id}   change its exemption type
    DELETE /rm-exemptions/{user_id}   remove it (?reason=)

The owner is always the authenticated admin; another admin's user does not exist here.
"""

from typing import List, Optional

from fastapi import APIRouter, Depends, Query, Response, status
from supabase import Client

from app.api.deps import CurrentUser, get_current_user, get_db
from app.schemas.rm_exemption import Exemption, ExemptionCreate, ExemptionEvent, ExemptionUpdate
from app.services import rm_exemption_service, rm_surplus_service

router = APIRouter(prefix="/rm-exemptions", tags=["Exempted IDs"])


@router.get("", response_model=List[Exemption], summary="The exempted IDs")
def list_exemptions(
    q: Optional[str] = Query(None, max_length=200),
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> List[Exemption]:
    return rm_exemption_service.list_exemptions(db, current_user.id, q)


@router.get("/history", response_model=List[ExemptionEvent], summary="Exemption history, newest first")
def exemption_history(
    q: Optional[str] = Query(None, max_length=200),
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> List[ExemptionEvent]:
    return rm_exemption_service.history(db, current_user.id, q)


@router.post("", response_model=Exemption, status_code=status.HTTP_201_CREATED, summary="Exempt one user ID")
def add_exemption(
    body: ExemptionCreate,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> Exemption:
    result = rm_exemption_service.add(db, current_user.id, body.username, body.exemption_type, body.reason)
    rm_surplus_service.sync_if_approval_rule(db, current_user.id)
    return result


@router.put("/{user_id}", response_model=Exemption, summary="Change the exemption type")
def change_exemption(
    user_id: str,
    body: ExemptionUpdate,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> Exemption:
    result = rm_exemption_service.change(db, current_user.id, user_id, body.exemption_type, body.reason)
    rm_surplus_service.sync_if_approval_rule(db, current_user.id)
    return result


@router.delete("/{user_id}", status_code=status.HTTP_204_NO_CONTENT, summary="Remove an exemption")
def remove_exemption(
    user_id: str,
    reason: Optional[str] = Query(None, max_length=500),
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> Response:
    rm_exemption_service.remove(db, current_user.id, user_id, reason)
    rm_surplus_service.sync_if_approval_rule(db, current_user.id)
    return Response(status_code=status.HTTP_204_NO_CONTENT)
