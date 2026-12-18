# Spec Delta

## Purpose
Show on the iPhone's Lock Screen and Dynamic Island what Tinyfin is moving: downloads from the
server and titles going to the car, while it moves.

## ADDED Requirements

### Requirement: One activity for what is moving
While downloads or car-sync uploads are under way, the iPhone app SHALL show one Live Activity on
the Lock Screen and in the Dynamic Island. It SHALL show a line for each direction that has work:
downloads (titles left and overall percentage) and the car (titles left, overall percentage and
the sending rate). There SHALL be no setting for it beyond the system's Live Activities switch.

#### Scenario: Sending to the car
- **WHEN** five titles are queued for the car and two have arrived
- **THEN** the Lock Screen shows "Sending to car · 3 left" with the overall percentage and the rate

#### Scenario: Both directions
- **WHEN** two films are downloading while a third is being sent to the car
- **THEN** the activity shows a downloading line and a car line

### Requirement: Start and end with the transfers
The activity SHALL start when a transfer starts while the app is in the foreground, and SHALL end
once nothing is moving, showing a short done state ("Car is up to date", "Downloads finished") for
a few seconds. A transfer that starts while the app is not in the foreground (iOS doesn't allow
starting one then) SHALL be shown from the next time the app comes to the foreground.

#### Scenario: All sent
- **WHEN** the last queued title arrives in the car and no download is running
- **THEN** the activity shows "Car is up to date" and goes away a few seconds later

#### Scenario: Started from the Sync to Car shortcut
- **WHEN** the Shortcuts automation starts a sync with the phone locked
- **THEN** no activity appears until the user opens the app while the transfer is still running

### Requirement: Updates as often as iOS allows
While the app runs, the activity SHALL update at most about once a second. While the app is
suspended it SHALL update whenever iOS gives the app time, which is when a file finishes; between
those the activity SHALL NOT claim live progress it doesn't have.

#### Scenario: Phone locked during a film
- **WHEN** the phone is locked while a film is going to the car
- **THEN** the activity keeps its last numbers and moves on when the film arrives, rather than showing a rate that stopped
