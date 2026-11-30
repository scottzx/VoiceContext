import Foundation

/// Product presets live in the host; the shared runtime only applies policy.
@MainActor
enum VoiceAgentConfiguration {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        AppNavigationCenter.shared.presentationBlockReason = {
            YimaPlacesSaveConfirmation.shared.isPresenting ? "请先确认或取消地点收藏，再跳转页面。" : nil
        }
        AsyncTaskNoticeManager.shared.historyOnlyTaskTypes.insert("story_playback")
        #if DISABLE_ISH_RUNTIME
        AgentRuntimePolicies.bootsShellForUnconfiguredSessions = false
        #endif
        AgentRuntimePolicies.hostTools = [YimaItemsAgentTool.definition, YimaPlacesAgentTool.definition, AppNavigationTool.definition, AppPresentationTool.definition]
        // The minutes run is a document task: read, create and edit text files,
        // nothing else. `shell_execute` and `browser_use` stay out of the tool
        // set, so the two steps cannot reach the network — the guarantee is the
        // registered policy, not a line of prompt. Under DISABLE_ISH_RUNTIME the
        // file tools operate directly on the app workspace via WorkspacePathRouter.
        AgentRuntimePolicies.register(source: MeetingMinutesRuntime.source, policy: .init(
            toolPolicyOverride: .standalone,
            allowedTools: MeetingMinutesRuntime.allowedTools,
            blockedTools: MeetingMinutesRuntime.blockedTools,
            noticeAllowedTools: [],
            allowsLiteMode: false, allowsAutomaticSpeech: false,
            headless: true, requiresIdle: true,
            prompt: { _, memoryEnabled, _ in MeetingMinutesPrompt.systemPrompt(memoryEnabled: memoryEnabled) }
        ))
        AgentRuntimePolicies.primaryAgentID = XiaolanAgent.id
        AgentRuntimePolicies.mainSessionSources[XiaolanAgent.id] = "xiaolan_voice"
        let shared: Set<String> = ["answer_user", "apple_native", "yima_items", "memory_get", "memory_write"]
        let common = shared.union(SubagentTools.names)
        let reply = AgentReplyDeliveryPolicy(
            definition: MeetingAnswerUserTool.definition,
            canRequest: { MeetingAnswerUserTool.canRequestDelivery(sessionID: $0) },
            reminder: MeetingAnswerUserTool.deliveryReminder,
            didDeliver: { MeetingAnswerUserTool.didDeliver(sessionID: $0) }
        )
        let executionGeneration: @MainActor (String) -> UInt64? = {
            XiaolanVoiceController.shared.executionGeneration(sessionID: $0)
        }
        for (source, meeting) in [("meeting_assistant", true), ("xiaolan_voice", false)] {
            AgentRuntimePolicies.register(source: source, policy: .init(
                toolPolicyOverride: .orchestrator,
                allowedTools: meeting ? common : common.union(["app_navigation", "app_present", "story_player", "yima_places", ChatHistorySearchTool.name]),
                noticeAllowedTools: ["answer_user"],
                additionalTools: meeting ? [MeetingAppleTool.definition] : [MeetingAppleTool.definition, StoryPlayerTool.definition],
                replyDelivery: reply, allowsLiteMode: false, allowsAutomaticSpeech: false,
                headless: true, requiresIdle: true, requiresNoticeReplyBinding: true,
                bindsTypedTurnReply: !meeting,
                requiresNavigationBinding: !meeting, restoresSourceOnLoad: true,
                executionGeneration: meeting ? nil : executionGeneration,
                prompt: { agentID, memoryEnabled, noticeDriven in
                    VoiceAgentPrompt.render(agentId: agentID, memoryEnabled: memoryEnabled,
                                            noticeDriven: noticeDriven, meeting: meeting)
                }
            ))
        }
    }
}
