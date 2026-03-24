# CLI Arguments

`Valdis` currently supports the following launch arguments.

These are app launch arguments, not environment variables. Pass them from Xcode's scheme, UI tests, or when launching the app binary directly.

## `--reset-settings`

Resets app settings stored in user defaults before startup.

Use this when you want a clean settings state without touching persisted chats, provider instances, or history.

## `--reset-data`

Removes setup-related persisted data before startup.

Current scope:
- provider instances
- role selections
- installable resources
- last-used resources
- last-used instances

This does not remove conversation history.

## `--reset-history`

Removes persisted conversation history before startup.

Current scope:
- messages
- attachments and their local files
- conversations
- history sync state

This does not remove setup/provider configuration.

## `--demo-location=LAT,LON[,ACCURACY]`

Overrides the current-location dependency used by location-aware tools such as `nearby_places`.

Format:
```text
--demo-location=<latitude>,<longitude>[,<horizontal_accuracy_meters>]
```

Rules:
- `latitude` must be in `[-90, 90]`
- `longitude` must be in `[-180, 180]`
- `horizontal_accuracy_meters` is optional and must be `>= 0`
- if accuracy is omitted, the app uses `15`

Examples:
```text
--demo-location=-16.5004,-151.7415,20
--demo-location=-77.8419,166.6863,50
--demo-location=25.1412,55.1853
```

Notes:
- this affects the current-location lookup path only
- this is intended for demos, recordings, and UI-test-style scenarios
- malformed values are treated as an invalid demo override configuration

