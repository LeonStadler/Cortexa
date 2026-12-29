extension MacAppState {
    var remoteProviderAPIKeyDraft: String {
        get { aiProviderController.remoteProviderAPIKeyDraft }
        set { aiProviderController.setRemoteProviderAPIKeyDraft(newValue) }
    }
}
