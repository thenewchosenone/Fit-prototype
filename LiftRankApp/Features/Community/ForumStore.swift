import Foundation

@MainActor
final class ForumStore {
    private var service: any ForumService
    var replyDrafts: [UUID: [UUID: (body: String, parentID: UUID?)]] = [:]

    init(service: any ForumService) {
        self.service = service
    }

    func updateService(_ service: any ForumService) {
        self.service = service
    }

    func isAdministrator() async throws -> Bool {
        try await service.isAdministrator()
    }

    func moderate(postID: UUID, action: String, reason: String) async throws {
        try await service.moderate(postID: postID, action: action, reason: reason)
    }

    func directory(viewerID: UUID) async throws -> (communities: [ForumCommunity], statuses: [UUID: String]) {
        try await service.directory(viewerID: viewerID)
    }

    func followingFeed(viewerID: UUID, cursor: FollowingFeedCursor?) async throws -> FollowingFeedPage {
        try await service.followingFeed(viewerID: viewerID, cursor: cursor)
    }

    func watchedPosts(limit: Int, offset: Int, viewerID: UUID) async throws -> [ForumPost] {
        try await service.watchedPosts(limit: limit, offset: offset, viewerID: viewerID)
    }

    func posts(communityID: UUID?, limit: Int, offset: Int, viewerID: UUID) async throws -> [ForumPost] {
        try await service.posts(communityID: communityID, limit: limit, offset: offset, viewerID: viewerID)
    }

    func search(query: String, communityID: UUID?, feed: String, sort: String,
                cursor: ForumSearchCursor?, viewerID: UUID) async throws -> ForumSearchPage? {
        try await service.search(query: query, communityID: communityID, feed: feed, sort: sort,
                                 cursor: cursor, viewerID: viewerID)
    }

    func thread(postID: UUID, viewerID: UUID) async throws -> ForumThread? {
        try await service.thread(postID: postID, viewerID: viewerID)
    }

    func join(communityID: UUID, requestNote: String) async throws -> String {
        try await service.join(communityID: communityID, requestNote: requestNote)
    }

    func setMembership(communityID: UUID, joined: Bool, viewerID: UUID) async throws -> String {
        try await service.setMembership(communityID: communityID, joined: joined, viewerID: viewerID)
    }

    func createPost(_ draft: ForumPostDraft) async throws -> ForumPost {
        guard CommunityContentPolicy.allows(draft.title, draft.body, draft.tag ?? "") else {
            throw LiftRankServiceError.invalidInput(CommunityContentPolicy.rejectionMessage)
        }
        guard !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              draft.title.count <= 180, draft.body.count <= 10000 else {
            throw LiftRankServiceError.invalidInput("Use a title up to 180 characters and a discussion up to 10,000 characters.")
        }
        return try await service.createPost(draft)
    }

    func mediaURL(for attachment: ForumAttachment) async throws -> URL {
        try await service.mediaURL(for: attachment)
    }

    func createComment(postID: UUID, body: String, parentCommentID: UUID?) async throws -> ForumComment {
        guard CommunityContentPolicy.allows(body) else { throw LiftRankServiceError.invalidInput(CommunityContentPolicy.rejectionMessage) }
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && body.count <= 5000 else { throw LiftRankServiceError.invalidInput("Text is empty or exceeds the character limit.") }
        return try await service.createComment(postID: postID, body: body, parentCommentID: parentCommentID)
    }

    func updatePost(postID: UUID, title: String, body: String) async throws -> ForumPost {
        guard CommunityContentPolicy.allows(title, body) else { throw LiftRankServiceError.invalidInput(CommunityContentPolicy.rejectionMessage) }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.count <= 180 && !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && body.count <= 10000 else { throw LiftRankServiceError.invalidInput("Text is empty or exceeds the character limit.") }
        return try await service.updatePost(postID: postID, title: title, body: body)
    }

    func updateComment(commentID: UUID, body: String) async throws -> ForumComment {
        guard CommunityContentPolicy.allows(body) else { throw LiftRankServiceError.invalidInput(CommunityContentPolicy.rejectionMessage) }
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && body.count <= 5000 else { throw LiftRankServiceError.invalidInput("Text is empty or exceeds the character limit.") }
        return try await service.updateComment(commentID: commentID, body: body)
    }

    func deletePost(postID: UUID) async throws {
        try await service.deletePost(postID: postID)
    }

    func deleteComment(commentID: UUID) async throws {
        try await service.deleteComment(commentID: commentID)
    }

    func toggleVote(on post: ForumPost, direction: Int) async throws -> ForumPost {
        guard direction == 1 || direction == -1 else {
            throw LiftRankServiceError.invalidInput("Choose an upvote or downvote.")
        }
        let nextValue: Int? = post.currentUserVote == direction ? nil : direction
        try await service.vote(postID: post.id, value: nextValue)
        var updated = post
        updated.voteCount += (nextValue ?? 0) - (post.currentUserVote ?? 0)
        updated.currentUserVote = nextValue
        return updated
    }

    func vote(commentID: UUID, value: Int?) async throws {
        try await service.vote(commentID: commentID, value: value)
    }

    func watch(postID: UUID, watched: Bool) async throws {
        try await service.watch(postID: postID, watched: watched)
    }

    func report(targetType: String, targetID: UUID, communityID: UUID?, reason: String, note: String) async throws {
        try await service.report(targetType: targetType, targetID: targetID, communityID: communityID, reason: reason, note: note)
    }
}
