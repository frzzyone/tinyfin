# Spec Delta

## ADDED Requirements

### Requirement: Series page on the TV
A series page SHALL show the season pills and that season's episodes as a sideways row of cards with
still, number and title, time left and two lines of overview, opening on the season of the next-up
episode with that card in view, so moving down from the pills lands on it. Play/Pause on a focused episode card SHALL play it, resuming where
it stopped, without opening its page.

#### Scenario: Opens on next up
- **WHEN** the user's next-up episode is S2 E6 and they open the series
- **THEN** Season 2 is picked and the S2 E6 card is in view

#### Scenario: Play an episode from the row
- **WHEN** the user moves focus to an episode card and presses Play/Pause
- **THEN** that episode plays without opening its page
