"""
Aggregates all v1 endpoint routers into a single router that main.py mounts
under the /api/v1 prefix. The health endpoints are public; every other
router's endpoints require a logged-in admin (see app/core/auth.py).
"""

from fastapi import APIRouter

from app.api.v1.endpoints import bonus, carry_forward, customer_reports, date_corrections, db_health, exports, health, ledger, lr, referrals, reports, rm_exemptions, rm_surplus, settings, user_table, users, whatsapp

api_router = APIRouter()

api_router.include_router(health.router)
api_router.include_router(db_health.router)
api_router.include_router(reports.router)
api_router.include_router(bonus.router)
api_router.include_router(carry_forward.router)
api_router.include_router(user_table.router)
api_router.include_router(rm_surplus.router)
api_router.include_router(rm_exemptions.router)
api_router.include_router(date_corrections.router)
api_router.include_router(referrals.router)
api_router.include_router(ledger.router)
api_router.include_router(lr.router)
api_router.include_router(exports.router)
api_router.include_router(users.router)
api_router.include_router(settings.router)
api_router.include_router(whatsapp.router)
api_router.include_router(whatsapp.tools_router)
api_router.include_router(customer_reports.router)
api_router.include_router(customer_reports.tools_router)
