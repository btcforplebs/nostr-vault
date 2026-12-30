import SwiftUI

extension FeedView {
    /// A Languages pick, from the toolbar button, the overflow menu or the
    /// Mac header. A pick that changes nothing saves nothing: every config
    /// write redraws the feed.
    func setGlobalLanguages(_ codes: [String]) {
        guard let codes = FeedLanguage.changedPick(codes, current: configService.config.globalFeedLanguages) else { return }
        configService.config.globalFeedLanguages = codes
        configService.save()
        feedService.recomputeFilteredNotes()
    }

    @ViewBuilder
    var feedTrailingToolbarMenu: some View {
        Menu {
            // One entry per layout rather than a cycle — a menu can show where
            // each choice leads, which a single cycling button cannot.
            if currentFeedHasLayouts {
                ForEach(FeedLayoutMode.allCases, id: \.self) { mode in
                    if mode != .threaded || currentFeedSupportsThreading {
                        Button {
                            setLayoutModeForCurrentFeed(mode)
                        } label: {
                            Label(mode.displayName, systemImage: layoutModeForCurrentFeed == mode ? "checkmark" : mode.symbolName)
                        }
                    }
                }

                Divider()
            }

            if feedService.feedMode == .reels {
                Button { reelsService.setScope(.following) } label: {
                    Label("Following", systemImage: !reelsService.isClassic && reelsService.scope == .following ? "checkmark" : "person.2")
                }
                Button { reelsService.setScope(.global) } label: {
                    Label("Global", systemImage: !reelsService.isClassic && reelsService.scope == .global ? "checkmark" : "globe")
                }
                Button { reelsService.showClassic() } label: {
                    Label("Classic vines", systemImage: reelsService.isClassic ? "checkmark" : "film.stack")
                }
                if reelsService.scope == .global && !reelsService.isClassic {
                    Divider()
                    trustScopeMenuItems
                }
            } else if feedService.feedMode == .media {
                Button {
                    feedService.mediaFeedMode = .following
                    feedService.refreshAfterContactLoad()
                } label: {
                    Label("Following", systemImage: feedService.mediaFeedMode == .following ? "checkmark" : "person.2")
                }
                Button { setMediaGlobal() } label: {
                    Label("Global", systemImage: feedService.mediaFeedMode == .following ? "globe" : "checkmark")
                }
                if feedService.mediaFeedMode == .global {
                    Divider()
                    trustScopeMenuItems
                }
            } else if feedService.feedMode == .recipes {
                Button { recipeService.setScope(.following) } label: {
                    Label("Following", systemImage: recipeService.scope == .following ? "checkmark" : "person.2")
                }
                Button { recipeService.setScope(.global) } label: {
                    Label("Global", systemImage: recipeService.scope == .following ? "globe" : "checkmark")
                }
                if recipeService.scope == .global {
                    Divider()
                    trustScopeMenuItems
                }
            } else if feedService.feedMode == .articles {
                Button { setArticlesFeedMode(.following) } label: {
                    Label("Following", systemImage: feedService.articlesFeedMode == .following ? "checkmark" : "person.2")
                }
                Button { setArticlesFeedMode(.global) } label: {
                    Label("Global", systemImage: feedService.articlesFeedMode == .following ? "globe" : "checkmark")
                }
                if feedService.articlesFeedMode == .global {
                    Divider()
                    trustScopeMenuItems
                }
            } else if feedService.feedMode == .polls {
                Button { PollsFeed.setScope(.following) } label: {
                    Label("Following", systemImage: feedService.pollsFeedMode == .following ? "checkmark" : "person.2")
                }
                Button { PollsFeed.setScope(.global) } label: {
                    Label("Global", systemImage: feedService.pollsFeedMode == .following ? "globe" : "checkmark")
                }
                if feedService.pollsFeedMode == .global {
                    Divider()
                    trustScopeMenuItems
                }
                Divider()
                PollStatusFilterMenuItems(selected: feedService.pollStatusFilter)
                Divider()
                Button {
                    configService.config.autoLoadNewPosts.toggle()
                    configService.save()
                } label: {
                    Label("Auto-load", systemImage: configService.config.autoLoadNewPosts ? "bolt.circle.fill" : "bolt.circle")
                }
            } else if feedService.feedMode == .marketplace {
                Button { marketplaceService.setScope(.following) } label: {
                    Label("Following", systemImage: marketplaceService.scope == .following ? "checkmark" : "person.2")
                }
                Button { marketplaceService.setScope(.global) } label: {
                    Label("Global", systemImage: marketplaceService.scope == .global ? "checkmark" : "globe")
                }
                if marketplaceService.scope == .global {
                    Divider()
                    trustScopeMenuItems
                }
            } else if feedService.feedMode == .hashtags {
                trustScopeMenuItems
            } else if feedService.feedMode == .relays {
                Button { RelaysFeedStore.shared.showingPicker = true } label: {
                    Label("Choose relays", systemImage: FeedMode.relays.symbolName)
                }
                Divider()
                trustScopeMenuItems
            } else if feedService.feedMode == .groups {
                GroupsFeedFoldedMenuItems()
            } else if feedService.feedMode == .music {
                AudioToolbarMenuItems()
            } else if feedService.feedMode == .live {
                Button { liveService.setScope(.following) } label: {
                    Label("Following", systemImage: liveService.scope == .following ? "checkmark" : "person.2")
                }
                Button { liveService.setScope(.global) } label: {
                    Label("Global", systemImage: liveService.scope == .following ? "globe" : "checkmark")
                }
                if liveService.scope == .global {
                    Divider()
                    trustScopeMenuItems
                }
            } else if feedService.feedMode == .popular {
                PopularAudienceMenuItems(selected: feedService.popularFilter, onSelect: setPopularFilter)
                Divider()
                Button {
                    feedService.showPopularEngagement.toggle()
                } label: {
                    Label(feedService.showPopularEngagement ? "Hide ranks" : "Show ranks", systemImage: "flame")
                }
            } else {
                Button {
                    configService.config.autoLoadNewPosts.toggle()
                    configService.save()
                } label: {
                    Label("Auto-load", systemImage: configService.config.autoLoadNewPosts ? "bolt.circle.fill" : "bolt.circle")
                }
                // A Toggle, so the menu ticks Reposts while they show (#3977).
                Toggle(isOn: Binding(
                    get: { configService.config.showReposts },
                    set: { on in
                        configService.config.showReposts = on
                        configService.save()
                        feedService.recomputeFilteredNotes()
                    }
                )) {
                    Label("Reposts", systemImage: "arrow.2.squarepath")
                }
                // Same rule as the inline toolbar: Global has no replies.
                if feedService.feedMode != .global && !feedService.feedMode.isLocalDvm {
                    Button {
                        configService.config.showReplies.toggle()
                        configService.save()
                        feedService.recomputeFilteredNotes()
                    } label: {
                        Label("Replies", systemImage: configService.config.showReplies ? "message.fill" : "message")
                    }
                }
                if feedService.feedMode == .global {
                    trustScopeMenuItems
                    Menu {
                        LanguageFilterMenuItems(selected: configService.config.globalFeedLanguages) { codes in
                            setGlobalLanguages(codes)
                        }
                    } label: {
                        Label("Languages", systemImage: "character.bubble")
                    }
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.appSystem(size: 15, weight: .semibold))
                .foregroundColor(.accentText)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
    }
}
