# Spec Delta

## MODIFIED Requirements

### Requirement: Open without a connection
Opened with no network, or with the server out of reach, the iPhone app SHALL open on Home, leading
with what the downloads can play (see iphone-offline-browsing), and SHALL keep the Downloads tab
ready to play. Home and the libraries SHALL show what the phone last loaded instead of failing.

#### Scenario: Flight mode
- **WHEN** the user opens the app in flight mode with downloads on the phone
- **THEN** it opens on Home with Continue watching and Next up from the downloads, ready to play, and the Downloads tab lists them as before
