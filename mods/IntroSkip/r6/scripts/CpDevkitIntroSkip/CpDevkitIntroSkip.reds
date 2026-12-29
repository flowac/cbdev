module CpDevkitIntroSkip

// Standalone zero-dependency Patch 2.51 intro, engagement, save-load Space prompt,
// and startup-only popup skip mod.
// Dependencies: REDscript 1.0.5+ only (no Codeware, ArchiveXL, or TweakXL).
// Manual user actions (GOG/MYREWARDS button, version/patch notes button,
// Emporium features button, expansion banner click, and save-load mod updates)
// are preserved untouched.

// ---------------------------------------------------------------------------
// 1. Fast Travel Loading Screen for Save Loads (Zero Recap, Zero Flicker, Zero Space)
// ---------------------------------------------------------------------------

@addMethod(inkGameController)
protected func CpIntroSkipUseFastTravelLoadingScreen() -> Void {
  let nextLoadingTypeEvt: ref<inkSetNextLoadingScreenEvent> = new inkSetNextLoadingScreenEvent();
  nextLoadingTypeEvt.SetNextLoadingScreenType(inkLoadingScreenType.FastTravel);
  this.QueueBroadcastEvent(nextLoadingTypeEvt);
}

@wrapMethod(SingleplayerMenuGameController)
protected cb func OnSaveMetadataReady(info: ref<SaveMetadataInfo>) -> Bool {
  if IsDefined(info) {
    // Suppress LoadBackgroundWidget(info.initialLoadingScreenID) recap preload.
    info.initialLoadingScreenID = 0ul;
  }
  let result: Bool = wrappedMethod(info);
  this.SetNextInitialLoadingScreen(0ul);
  this.CpIntroSkipUseFastTravelLoadingScreen();
  return result;
}

@wrapMethod(SingleplayerMenuGameController)
protected func HandleMenuItemActivate(data: ref<PauseMenuListItemData>) -> Bool {
  if IsDefined(data) && Equals(data.action, PauseMenuAction.QuickLoad) && this.m_savesCount > 0 && this.m_savesReady {
    this.SetNextInitialLoadingScreen(0ul);
    this.CpIntroSkipUseFastTravelLoadingScreen();
    if this.m_isModded && !this.IsEnableModVerification() {
      // Bypass opaque C++ LoadModdedSave(0) for local PC modded saves when Modio
      // verification is disabled, so vanilla calls LoadLastCheckpoint(false)
      // immediately after SetNextInitialLoadingScreen(0ul) + FastTravel setup.
      this.m_isModded = false;
      let result: Bool = wrappedMethod(data);
      this.m_isModded = true;
      return result;
    }
  }
  return wrappedMethod(data);
}

@replaceMethod(LoadGameMenuGameController)
private func LoadGame(controller: ref<LoadListItem>) -> Void {
  let animOptions: inkAnimOptions;
  this.SetNextInitialLoadingScreen(0ul);
  this.CpIntroSkipUseFastTravelLoadingScreen();
  if controller.IsModded() && this.IsEnableModVerification() {
    this.m_animProxy = this.PlayLibraryAnimation(this.m_transitToLoadingAnimName, animOptions);
    this.LoadModdedSave(controller.SaveIndex());
    if this.m_enableLoadingTransition {
      this.PlayTransitionAnimOnButtons(controller.ButtonIndex(), false);
    }
  } else {
    if this.GetSystemRequestsHandler().IsPreGame() {
      this.m_animProxy = this.PlayLibraryAnimation(this.m_transitToLoadingAnimName, animOptions);
      if this.m_enableLoadingTransition {
        this.PlayTransitionAnimOnButtons(controller.ButtonIndex(), false);
        this.m_animProxy.RegisterToCallback(inkanimEventType.OnFinish, this, n"OnTransitionFinishedPreGame");
        this.m_saveToLoadIndex = controller.SaveIndex();
        this.m_saveToLoadID = 0ul;
        this.m_isInputDisabled = true;
      } else {
        this.LoadSaveInGame(controller.SaveIndex());
      }
    } else {
      this.m_animProxy = this.PlayLibraryAnimation(this.m_transitToLoadingAnimName, animOptions);
      this.LoadSaveInGame(controller.SaveIndex());
      if this.m_enableLoadingTransition {
        this.PlayTransitionAnimOnButtons(controller.ButtonIndex(), false);
      }
    }
  }
}

@replaceMethod(LoadGameMenuGameController)
protected cb func OnTransitionFinishedPreGame(anim: ref<inkAnimProxy>) -> Bool {
  this.SetNextInitialLoadingScreen(0ul);
  this.CpIntroSkipUseFastTravelLoadingScreen();
  this.LoadSaveInGame(this.m_saveToLoadIndex);
  return true;
}

@addField(InitialLoadingScreenLogicController)
private let m_cpIntroSkipAnimSkipDispatched: Bool;

@wrapMethod(InitialLoadingScreenLogicController)
protected cb func OnInitialize() -> Bool {
  let result: Bool = wrappedMethod();
  if !this.m_cpIntroSkipAnimSkipDispatched {
    this.m_cpIntroSkipAnimSkipDispatched = true;
    this.OnAnimReadyForLoadingSkip();
  }
  return result;
}

@wrapMethod(InitialLoadingScreenLogicController)
protected func SetLoadProgress(progress: Float) -> Void {
  wrappedMethod(progress);
  if !this.m_cpIntroSkipAnimSkipDispatched && progress >= 0.99 {
    this.m_cpIntroSkipAnimSkipDispatched = true;
    this.OnAnimReadyForLoadingSkip();
  }
}

@wrapMethod(InitialLoadingScreenLogicController)
protected cb func OnAnimReadyForLoadingSkipEvent() -> Bool {
  if this.m_cpIntroSkipAnimSkipDispatched {
    return true;
  }
  this.m_cpIntroSkipAnimSkipDispatched = true;
  return wrappedMethod();
}

// ---------------------------------------------------------------------------
// 2. Engagement Screen ("Press Space / Breaching") Bypass
// ---------------------------------------------------------------------------

@wrapMethod(MenuScenario_PreGameSubMenu)
protected cb func OnHandleEngagementScreen(evt: ref<ShowEngagementScreen>) -> Bool {
  if IsDefined(evt) && evt.show {
    let menuState = this.GetMenusState();
    if IsDefined(menuState) {
      if NotEquals(this.m_currSubMenuName, n"") {
        menuState.DispatchEvent(this.m_currSubMenuName, n"OnBack");
      }
      menuState.CloseAllMenus();
    }
    this.CloseSubMenu();
    this.SwitchToScenario(n"MenuScenario_SingleplayerMenu");
    let postMenuState = this.GetMenusState();
    if IsDefined(postMenuState) {
      postMenuState.OpenMenu(n"singleplayer_menu");
    }
    return true;
  }
  return wrappedMethod(evt);
}

@wrapMethod(MenuScenario_PreGameSubMenu)
protected cb func OnHandleInitializeUserScreen(evt: ref<ShowInitializeUserScreen>) -> Bool {
  // Preserve OnCloseInitializeUserScreen() and requestsHandler.UpdateLaunchCounter()
  // on !evt.show so initialize_user_screen is never left mounted over singleplayer_menu.
  // Downstream auto popups (CheckPatchNotes, CheckEmporiumPopup, DisplayGog) are
  // suppressed individually below.
  return wrappedMethod(evt);
}

@wrapMethod(EngagementScreenGameController)
protected cb func OnInitialize() -> Bool {
  let result: Bool = wrappedMethod();
  inkVideoRef.Stop(this.m_backgroundVideo);
  return result;
}

// ---------------------------------------------------------------------------
// 3. Startup-Only Popup Suppression (Manual Clicks Preserved)
// ---------------------------------------------------------------------------

@addMethod(SingleplayerMenuGameController)
private func CpIntroSkipResolveUISystem() -> ref<UISystem> {
  if IsDefined(this.m_uiSystem) {
    return this.m_uiSystem;
  }
  let player = this.GetPlayerControlledObject();
  if IsDefined(player) {
    return GameInstance.GetUISystem(player.GetGame());
  }
  return null;
}

@addMethod(SingleplayerMenuGameController)
private func CpIntroSkipMarkAllSeen(uiSystem: ref<UISystem>) -> Void {
  if !IsDefined(uiSystem) {
    return;
  }
  uiSystem.SetIsEulaAccepted(true);
  uiSystem.SetAndSaveHasTelemetryScreenBeenDisplayed(true);
  uiSystem.UpdatePitchScreenLastSeenPatch();
  uiSystem.MarkPatchIntroAsSeen(gameuiPatchIntro.Patch1500_NextGen);
  uiSystem.MarkPatchIntroAsSeen(gameuiPatchIntro.Patch1600);
  uiSystem.MarkPatchIntroAsSeen(gameuiPatchIntro.Patch2000);
  uiSystem.MarkPatchIntroAsSeen(gameuiPatchIntro.Patch2000_EP1);
  uiSystem.MarkPatchIntroAsSeen(gameuiPatchIntro.Patch2100);
  uiSystem.MarkPatchIntroAsSeen(gameuiPatchIntro.Patch2200);
  uiSystem.MarkPatchIntroAsSeen(gameuiPatchIntro.Patch2300);
  uiSystem.MarkPatchIntroAsSeen(gameuiPatchIntro.Patch2400);
  uiSystem.MarkPatchIntroAsSeen(gameuiPatchIntro.Patch2500);
  uiSystem.SetOneTimeMessageSeen(gameuiOneTimeMessage.EmporiumConsoleFeatures, true);
  uiSystem.SetOneTimeMessageSeen(gameuiOneTimeMessage.XboxCompatibilityLimitation, true);
}

@wrapMethod(SingleplayerMenuGameController)
protected cb func OnInitialize() -> Bool {
  // Guard vanilla L444 NULL deref on m_patchNotesCheckData.m_ownExpansion.
  if !IsDefined(this.m_patchNotesCheckData) {
    this.m_patchNotesCheckData = new PatchNotesCheckData();
  }
  let uiSystem = this.CpIntroSkipResolveUISystem();
  if IsDefined(uiSystem) {
    this.CpIntroSkipMarkAllSeen(uiSystem);
  }
  let result: Bool = wrappedMethod();
  // Override vanilla L386 SetNextInitialLoadingScreen(...) so CONTINUE uses
  // the clean Fast Travel loading screen (zero recap video, zero Space prompt).
  this.SetNextInitialLoadingScreen(0ul);
  this.CpIntroSkipUseFastTravelLoadingScreen();
  return result;
}

@wrapMethod(SingleplayerMenuGameController)
protected cb func OnPlayerAttach(playerPuppet: ref<GameObject>) -> Bool {
  if IsDefined(playerPuppet) {
    let uiSystem = GameInstance.GetUISystem(playerPuppet.GetGame());
    if IsDefined(uiSystem) {
      this.CpIntroSkipMarkAllSeen(uiSystem);
    }
  }
  return wrappedMethod(playerPuppet);
}

@wrapMethod(MenuScenario_SingleplayerMenu)
protected func DisplayGog() -> Void {
  // Suppress automatic startup GOG/MYREWARDS popup only.
  // Manual clicks via OnGogPressed -> OnGOGProfile() remain intact.
}

@wrapMethod(SingleplayerMenuGameController)
private func CheckPatchNotes() -> Void {
  // Suppress automatic patch-notes notification and pitch-screen redirect.
  // Manual clicks via OnGameVersionPress -> OpenPatchNotesPopup(true) remain intact.
  let uiSystem = this.CpIntroSkipResolveUISystem();
  if IsDefined(uiSystem) {
    uiSystem.MarkPatchIntroAsSeen(gameuiPatchIntro.Patch2000);
    uiSystem.MarkPatchIntroAsSeen(gameuiPatchIntro.Patch2100);
    uiSystem.MarkPatchIntroAsSeen(gameuiPatchIntro.Patch2200);
    uiSystem.MarkPatchIntroAsSeen(gameuiPatchIntro.Patch2300);
    uiSystem.MarkPatchIntroAsSeen(gameuiPatchIntro.Patch2400);
    uiSystem.MarkPatchIntroAsSeen(gameuiPatchIntro.Patch2500);
  }
  this.m_isPatch2NotificationShown = false;
}

@wrapMethod(SingleplayerMenuGameController)
private func CheckEmporiumPopup() -> Void {
  // Suppress automatic one-time Emporium features popup.
  // Manual clicks via OnEmporiumFeaturesPress -> ShowEmporiumPopup() remain intact.
  let uiSystem = this.CpIntroSkipResolveUISystem();
  if IsDefined(uiSystem) {
    uiSystem.SetOneTimeMessageSeen(gameuiOneTimeMessage.EmporiumConsoleFeatures, true);
  }
}

@wrapMethod(SingleplayerMenuGameController)
private func OpenStartupCheckPopup(
  modInfoList: array<ModToUpdateInfo>,
  bHaveDeletedModsBeenRemoved: Bool,
  bShouldDisplayThumbnail: Bool,
  bShouldDisplayModName: Bool,
  bModsDefaultSelected: Bool
) -> Void {
  // Suppress automatic startup Modio outdated-mods popup.
  // Save-load OpenUpdateModsPopup(...) remains intact.
}

@wrapMethod(SingleplayerMenuGameController)
protected cb func OnShowModioTerms(userData: ref<IScriptable>) -> Bool {
  // Suppress automatic Modio terms popup on main menu entry.
  return true;
}

@wrapMethod(PopupsManager)
protected cb func OnUpdateModsRequest(evt: ref<UpdateModsPopupEvent>) -> Bool {
  // Skip startup-only mod update popups without setting m_activePopUp = true.
  // Preserve save-load mod update prompts (bIsForLoadingASave == true).
  if IsDefined(evt) && !evt.bIsForLoadingASave {
    return true;
  }
  return wrappedMethod(evt);
}

@wrapMethod(PopupsManager)
protected cb func OnExpansionPopupRequest(evt: ref<OpenExpansionPopupEvent>) -> Bool {
  // Skip automatic non-forced expansion popups while preserving manual banner clicks (m_forcibly == true).
  if IsDefined(evt) && !evt.m_forcibly {
    return true;
  }
  return wrappedMethod(evt);
}

// ---------------------------------------------------------------------------
// 4. Clean-Profile Safety-Net Redirects for EULA / Pitch / Telemetry Scenarios
// ---------------------------------------------------------------------------

@wrapMethod(MenuScenario_EULA)
protected cb func OnEnterScenario(prevScenario: CName, userData: ref<IScriptable>) -> Bool {
  this.CloseSubMenu();
  this.SwitchToScenario(n"MenuScenario_SingleplayerMenu");
  return true;
}

@wrapMethod(MenuScenario_Pitch)
protected cb func OnEnterScenario(prevScenario: CName, userData: ref<IScriptable>) -> Bool {
  this.CloseSubMenu();
  this.SwitchToScenario(n"MenuScenario_SingleplayerMenu");
  return true;
}

@wrapMethod(MenuScenario_Telemetry)
protected cb func OnEnterScenario(prevScenario: CName, userData: ref<IScriptable>) -> Bool {
  this.CloseSubMenu();
  this.SwitchToScenario(n"MenuScenario_SingleplayerMenu");
  return true;
}
