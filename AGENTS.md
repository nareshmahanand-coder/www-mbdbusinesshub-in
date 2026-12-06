# Project Architecture Notes

- Paid entitlements and agent earnings are written only by trusted server-side payment fulfillment after the provider capture is verified, so client state cannot grant paid access.
- Admin merchant approval uses a protected server action and confirms the persisted status, because database triggers may protect verification fields.
- Agent referral rosters are returned by an authenticated, caller-bound database function with minimized identity fields, keeping profile-table access private.