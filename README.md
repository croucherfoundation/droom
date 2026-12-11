# Droom

This is a minimal system for secure document and event distribution. It provides a calendar, library and user directory with excellent integration and very little else.

## Status

Brand new. In progress. Little bit volatile, perhaps.

## Installation

In your gemfile:

    gem "droom"

To migrate:

    rake droom:install:migrations
    rake db:migrate

## Sign-in returns

The sign-in page recognises the Warden-resolved session independently of shared-cookie
freshness, refreshes the shared cookie, and returns to `backto` without rotating the
session. Missing/expired sessions use the existing sign-in page; failed attempts retain
the destination. `backto` is already decoded by Rails and must not be decoded again.
Cross-host returns are restricted to HTTP(S) Croucher hosts.

Run the controller regressions without booting the legacy dummy application:

```sh
rspec --options /dev/null test/session_return_spec.rb
```

## CSW staff authentication

The opt-in staff handoff uses `Settings.csw_authentication` with an enabled boolean
flag, a 1-60 second TTL, and exact HTTPS Croucher-origin and CSW-callback allowlists.
Disabled endpoints return 404; empty allowlists are not a live configuration.

`GET /csw/staff-authentication/authorize` reuses the central session and returns
a single-use opaque code bound to the callback and PKCE challenge.
`POST /api/csw/staff-authentication/redeem` and
`POST /api/csw/staff-authentication/verify` require a server bearer credential
derived by HMAC-SHA256 from `DROOM_AUTH_SECRET` (or `Settings.auth.secret`) and
`csw-staff-authentication-v1`. Use `droom_client`, not browser JavaScript, for
these calls. The issuer must use a shared atomic cache across workers.

`CSW_DASHBOARD_URL` identifies the approved public CSW Rails origin; the issuer
accepts only its exact `/api/csw/staff-authentication/callback` URL from the
callback allowlist.

Staff recognition revalidates central activity, timeout, and existing permissions;
it neither provisions attendees nor grants attendee booking access.

## Rich Text Sanitizer Foundation

`Droom::SafeHtmlSanitizer` provides a centralized allowlist sanitizer for rich-text fields.

Usage:

```ruby
sanitized = Droom::SafeHtmlSanitizer.sanitize(input_html)
```

Notes:
- Nil-safe input handling (`nil` returns empty string).
- Explicit allowlist tags and attributes.
- Unsafe link protocols (for example `javascript:`) are stripped.
- This is foundation-only; host apps must opt in explicitly per rich-text field.

## Rich Text Opt-In Pattern (D2-AM)

`Droom::RichText::OptIn` defines the reusable model opt-in contract for rich-text attributes without global string sanitization.

```ruby
class ExampleRecord
  include Droom::RichText::OptIn

  rich_text_attributes :description, :notes
end
```

`Droom::RichText::CleanupRunner` provides the cleanup contract for dry-run, batching, and idempotent reprocessing.
    

## Copyright

2012 Spanner Ltd. Released under the same terms as rails.