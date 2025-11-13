# Setup Validation Simplification Plan

Goal: forms under `Setup` should only reflect user inputs, while “is this provider configured?” is derived exclusively from Selection + `SessionStateStore`. No local status enums, no duplicated phase fields.

## Steps

1. **Remove local status fields**
   - In `OllamaSetupFeature` and `ServerBackedSetupFeature`, drop `Status`, `isValid`, `sessionPhase`, `sessionFailureMessage`, and `updateValidity()`.
   - Reducers keep only the raw form inputs (`host`, `port`, `baseURL`, `bearer`, etc.) and the pending side effects.

2. **Make SessionState the only lifecycle signal**
   - Views already get `SessionState` via `SessionStateStore`; rely on it for spinners/error banners.
   - `submit` effects still update storage/selection, but they no longer toggle local status — the UI waits for Selection + SessionState to reflect the change.

3. **Derive provider validity centrally**
   - Add a helper on `CapabilitySetupFeature.State` that computes `isProviderConfigured` using:
     - latest `RoleSelectionRecord` for the capability, and
     - the `SessionState` (via `SessionStateStore`) for connectivity.
   - `CapabilitySetupView` and onboarding screens use this computed flag instead of child reducer state.

4. **Update UI bindings**
   - Disable the “Poke” button only when inputs are syntactically invalid (empty host, bad port). No async “checking” flag.
   - Inline validation messages come from pure functions over the current form fields (no stored error strings).

5. **Refresh tests**
   - `OllamaSetupFeatureTests` / `ServerBackedSetupFeatureTests`: remove expectations about `status/isValid`, verify only that form fields update and storage actions fire.
   - `CapabilitySetupFeatureTests`: adjust to the new `isProviderConfigured` logic by injecting mocked selection/session data.

6. **Cleanup docs**
   - Update `docs/CHANGELOG.md` once done.
   - Mention in `docs/architecture/sessions.md` that setup validity mirrors Selection + SessionState, with zero local proxies.
