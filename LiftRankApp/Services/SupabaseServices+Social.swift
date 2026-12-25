import Foundation
import Supabase

private struct ProfileSearchParameters: Encodable {
    let searchQuery: String
    let resultLimit: Int
    enum CodingKeys: String, CodingKey {
        case searchQuery = "search_query"
        case resultLimit = "result_limit"
    }
}

private struct BlockDTO: Codable {
    let blockerID: UUID
    let blockedID: UUID
    let createdAt: Date
    enum CodingKeys: String, CodingKey { case blockerID = "blocker_id", blockedID = "blocked_id", createdAt = "created_at" }
}

private struct ProfileReportParameters: Encodable {
    let targetUserID: UUID
    let reportReason: String
    let reportNote: String
    enum CodingKeys: String, CodingKey {
        case targetUserID = "target_user_id"
        case reportReason = "report_reason"
        case reportNote = "report_note"
    }
}

private struct FriendRelationshipDTO: Decodable {
    let id: UUID
    let userID: UUID
    let displayName: String
    let isIncoming: Bool
    let isAccepted: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case userID = "user_id", displayName = "display_name"
        case isIncoming = "is_incoming", isAccepted = "is_accepted"
    }
}

@MainActor
final class SupabaseSocialService: SocialService {
    private let client: SupabaseClient
    init(client: SupabaseClient) { self.client = client }
    func friendRequests() async throws -> [FriendRequest] {
        try await friendRequests(database: client.schema("public"))
    }

    func friendRequests(viewerID: UUID) async throws -> [FriendRequest] {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            return try await friendRequests(database: database)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private func friendRequests(database: PostgrestClient) async throws -> [FriendRequest] {
        do {
            let rows: [FriendRelationshipDTO] = try await database.rpc("get_friend_relationship_cards").execute().value
            return rows.map { FriendRequest(id: $0.id, userID: $0.userID, displayName: $0.displayName,
                isIncoming: $0.isIncoming, isAccepted: $0.isAccepted) }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func requestFriendship(userID: UUID) async throws {
        do { try await client.rpc("request_friendship", params: ["target_user_id": userID]).execute() }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func respondToFriendship(id: UUID, accept: Bool) async throws {
        struct Parameters: Encodable {
            let relationship_id: UUID
            let accept_request: Bool
        }
        do {
            try await client.rpc("respond_to_friendship", params: Parameters(relationship_id: id, accept_request: accept)).execute()
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func searchProfiles(query: String, limit: Int) async throws -> [PublicProfileCard] {
        try await searchProfiles(query: query, limit: limit, database: client.schema("public"))
    }

    func searchProfiles(query: String, limit: Int, viewerID: UUID) async throws -> [PublicProfileCard] {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            return try await searchProfiles(query: query, limit: limit, database: database)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private func searchProfiles(query: String, limit: Int, database: PostgrestClient) async throws -> [PublicProfileCard] {
        do {
            let rows: [ProfileCardDTO] = try await database.rpc(
                "search_profile_cards",
                params: ProfileSearchParameters(searchQuery: query, resultLimit: max(1, min(limit, 50)))
            ).execute().value
            return rows.map {
                PublicProfileCard(
                    id: $0.id, username: $0.username, displayName: $0.displayName, bio: $0.bio,
                    avatarPath: $0.avatarPath, ageBand: $0.ageBand,
                    sexCategory: $0.sexCategory.flatMap(SexCategory.init(rawValue:)),
                    city: $0.city, region: $0.region, countryCode: $0.countryCode,
                    primaryGymID: $0.primaryGymID, primaryGymName: $0.primaryGymName,
                    bodyweightPounds: $0.bodyweightPounds,
                    bodyweightLastUpdatedAt: $0.bodyweightLastUpdatedAt
                )
            }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }
    func report(userID: UUID, reason: ProfileReportReason, note: String) async throws {
        do {
            try await client.rpc(
                "report_profile",
                params: ProfileReportParameters(
                    targetUserID: userID,
                    reportReason: reason.rawValue,
                    reportNote: note
                )
            ).execute()
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }
    func block(userID: UUID) async throws { try await rpc("block_user", userID) }
    func unblock(userID: UUID) async throws { try await rpc("unblock_user", userID) }
    func blocks() async throws -> [UserBlockRecord] {
        do {
            let pageSize = 500
            var rows: [BlockDTO] = []
            var offset = 0
            while true {
                let page: [BlockDTO] = try await client.from("user_blocks")
                    .select()
                    .order("created_at", ascending: false)
                    .order("blocked_id")
                    .range(from: offset, to: offset + pageSize - 1)
                    .execute().value
                rows.append(contentsOf: page)
                guard page.count == pageSize else { break }
                offset += pageSize
            }
            return rows.map { .init(blockerID: $0.blockerID, blockedID: $0.blockedID, createdAt: $0.createdAt) }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }
    func blocks(viewerID: UUID) async throws -> [UserBlockRecord] {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            var records: [UserBlockRecord] = []
            let pageSize = 500
            while true {
                try Task.checkCancellation()
                let start = records.count
                let rows: [BlockDTO] = try await database.from("user_blocks").select()
                    .eq("blocker_id", value: viewerID.uuidString)
                    .order("blocked_id").range(from: start, to: start + pageSize - 1).execute().value
                guard rows.allSatisfy({ $0.blockerID == viewerID }) else { throw LiftRankServiceError.permissionDenied }
                records.append(contentsOf: rows.map { .init(blockerID: $0.blockerID, blockedID: $0.blockedID, createdAt: $0.createdAt) })
                if rows.count < pageSize { return records }
            }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }
    private func rpc(_ name: String, _ userID: UUID) async throws {
        do { try await client.rpc(name, params: ["target_user_id": userID]).execute() }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }
}

private struct ForumCommunityDTO: Codable {
    let id: UUID
    let slug: String
    let name: String
    let summary: String
    let details: String
    let category: String
    let visibility: String
    let accentHex: String

    enum CodingKeys: String, CodingKey {
        case id, slug, name, summary, details, category, visibility
        case accentHex = "accent_hex"
    }

    var model: ForumCommunity {
        ForumCommunity(id: id, slug: slug, name: name, summary: summary, details: details, category: category, visibility: visibility, accentHex: accentHex)
    }
}

private struct ForumMembershipDTO: Codable {
    let communityID: UUID
    let status: String

    enum CodingKeys: String, CodingKey {
        case communityID = "community_id"
        case status
    }
}

private struct ForumPostDTO: Codable {
    let id: UUID
    let communityID: UUID?
    let gymID: UUID?
    let authorID: UUID?
    let kind: String
    let title: String
    let body: String
    let tag: String?
    let liftID: UUID?
    let isPinned: Bool
    let isLocked: Bool
    let createdAt: Date
    let forumPostVotes: [ForumVoteDTO]?
    let forumComments: [ForumAggregateCountDTO]
    let attachments: [ForumAttachment]
    let mediaReviewedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, kind, title, body, tag, attachments
        case mediaReviewedAt = "media_reviewed_at"
        case communityID = "community_id"
        case gymID = "gym_id"
        case authorID = "author_id"
        case liftID = "lift_id"
        case isPinned = "is_pinned"
        case isLocked = "is_locked"
        case createdAt = "created_at"
        case forumPostVotes = "forum_post_votes"
        case forumComments = "forum_comments"
    }

    func model(currentUserID: UUID? = nil) -> ForumPost {
        let votes = forumPostVotes ?? []
        return ForumPost(id: id, communityID: communityID, gymID: gymID, authorID: authorID, kind: kind, title: title, body: body, tag: tag, liftID: liftID, isPinned: isPinned, isLocked: isLocked, createdAt: createdAt, voteCount: votes.reduce(0) { $0 + $1.value }, commentCount: forumComments.first?.count ?? 0, currentUserVote: votes.first(where: { $0.userID == currentUserID })?.value, attachments: attachments, mediaReviewedAt: mediaReviewedAt)
    }
}

private struct ForumSearchParameters: Encodable {
    static let pageSize = 50
    let query: String
    let communityID: UUID?
    let feed: String
    let sort: String
    let cursor: ForumSearchCursor?

    enum CodingKeys: String, CodingKey {
        case query = "search_query"
        case communityID = "community_filter"
        case feed = "feed_filter"
        case sort = "sort_order"
        case pageSize = "page_size"
        case cursor = "page_cursor"
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(query, forKey: .query)
        try fields.encode(communityID, forKey: .communityID)
        try fields.encode(feed, forKey: .feed)
        try fields.encode(sort, forKey: .sort)
        try fields.encode(Self.pageSize, forKey: .pageSize)
        try fields.encode(cursor, forKey: .cursor)
    }
}

private struct ForumSearchResponseDTO: Decodable {
    struct Item: Decodable {
        let id: UUID?
        enum CodingKeys: String, CodingKey { case id }

        init(from decoder: Decoder) throws {
            id = try? decoder.container(keyedBy: CodingKeys.self).decode(UUID.self, forKey: .id)
        }
    }

    let items: [Item]
    let nextCursor: ForumSearchCursor?
    let restartRequired: Bool

    enum CodingKeys: String, CodingKey {
        case items
        case nextCursor = "next_cursor"
        case restartRequired = "restart_required"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        items = try fields.decode([Item].self, forKey: .items)
        nextCursor = try fields.decode(ForumSearchCursor?.self, forKey: .nextCursor)
        restartRequired = try fields.decode(Bool.self, forKey: .restartRequired)
    }
}

private struct ForumVoteDTO: Codable {
    let userID: UUID
    let value: Int

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case value
    }
}

private struct ForumAggregateCountDTO: Codable {
    let count: Int
}

private struct ForumCommentDTO: Codable {
    let id: UUID
    let postID: UUID
    let authorID: UUID?
    let parentCommentID: UUID?
    let body: String
    let createdAt: Date
    let forumCommentVotes: [ForumVoteDTO]?

    enum CodingKeys: String, CodingKey {
        case id, body
        case postID = "post_id"
        case authorID = "author_id"
        case parentCommentID = "parent_comment_id"
        case createdAt = "created_at"
        case forumCommentVotes = "forum_comment_votes"
    }

    func model(currentUserID: UUID? = nil) -> ForumComment {
        ForumComment(
            id: id,
            postID: postID,
            authorID: authorID,
            parentCommentID: parentCommentID,
            body: body,
            createdAt: createdAt,
            voteCount: (forumCommentVotes ?? []).reduce(0) { $0 + $1.value },
            currentUserVote: forumCommentVotes?.first(where: { $0.userID == currentUserID })?.value
        )
    }
}

private struct ForumPostInsert: Encodable {
    let id: UUID
    let communityID: UUID
    let authorID: UUID
    let kind: String
    let title: String
    let body: String
    let tag: String?
    let liftID: UUID?
    let attachments: [ForumAttachment]

    enum CodingKeys: String, CodingKey {
        case id, kind, title, body, tag, attachments
        case communityID = "community_id"
        case authorID = "author_id"
        case liftID = "lift_id"
    }
}

private struct ForumCommentInsert: Encodable {
    let id: UUID
    let postID: UUID
    let authorID: UUID
    let parentCommentID: UUID?
    let body: String

    enum CodingKeys: String, CodingKey {
        case id, body
        case postID = "post_id"
        case authorID = "author_id"
        case parentCommentID = "parent_comment_id"
    }
}

private struct ForumPostContentUpdate: Encodable {
    let title: String
    let body: String
}

private struct ForumCommentContentUpdate: Encodable {
    let body: String
}

private struct JoinForumParameters: Encodable {
    let targetCommunityID: UUID
    let requestNote: String
    enum CodingKeys: String, CodingKey {
        case targetCommunityID = "target_community_id"
        case requestNote = "request_note"
    }
}

private struct ForumVoteInsert: Encodable {
    let postID: UUID
    let userID: UUID
    let value: Int
    enum CodingKeys: String, CodingKey {
        case postID = "post_id"
        case userID = "user_id"
        case value
    }
}

private struct ForumCommentVoteInsert: Encodable {
    let commentID: UUID
    let userID: UUID
    let value: Int
    enum CodingKeys: String, CodingKey {
        case commentID = "comment_id"
        case userID = "user_id"
        case value
    }
}

private struct ForumWatchInsert: Codable {
    let postID: UUID
    let userID: UUID
    enum CodingKeys: String, CodingKey { case postID = "post_id"; case userID = "user_id" }
}

private struct ForumReportInsert: Encodable {
    let id: UUID
    let communityID: UUID?
    let targetType: String
    let targetID: UUID
    let reporterID: UUID
    let reason: String
    let note: String
    enum CodingKeys: String, CodingKey {
        case id, reason, note
        case communityID = "community_id"
        case targetType = "target_type"
        case targetID = "target_id"
        case reporterID = "reporter_id"
    }
}

private struct ForumReportDTO: Codable {
    let id: UUID
    let communityID: UUID?
    let targetType: String
    let targetID: UUID
    let reason: String
    let note: String
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id, reason, note
        case communityID = "community_id"
        case targetType = "target_type"
        case targetID = "target_id"
        case createdAt = "created_at"
    }

    var model: ForumReport { ForumReport(id: id, communityID: communityID, targetType: targetType, targetID: targetID, reason: reason, note: note, createdAt: createdAt) }
}

private struct ModerateForumParameters: Encodable {
    let targetPostID: UUID
    let action: String
    let reason: String
    enum CodingKeys: String, CodingKey {
        case targetPostID = "target_post_id"
        case action, reason
    }
}

@MainActor
final class SupabaseForumService: ForumService {
    private let client: SupabaseClient

    init(client: SupabaseClient) { self.client = client }

    func search(query: String, communityID: UUID?, feed: String, sort: String,
                cursor: ForumSearchCursor?, viewerID: UUID) async throws -> ForumSearchPage? {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...100).contains(clean.unicodeScalars.count),
              !clean.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw LiftRankServiceError.invalidInput("Enter up to 100 characters without line breaks.")
        }
        let restart = ForumSearchPage(posts: [], nextCursor: nil, restartRequired: true)
        let params = ForumSearchParameters(query: clean, communityID: communityID, feed: feed, sort: sort, cursor: cursor)
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            let result: ForumSearchResponseDTO
            do {
                result = try await database.rpc("search_forum_posts_v1", params: params).execute().value
            } catch let error as PostgrestError where Self.missingForumSearch(error) {
                try checkForumSearchViewer(viewerID)
                return nil
            } catch let error as PostgrestError where cursor != nil && error.code == "22023" {
                try checkForumSearchViewer(viewerID)
                return restart
            }
            try checkForumSearchViewer(viewerID)
            if result.restartRequired { return restart }
            if let cursor, cursor == result.nextCursor { return restart }
            guard result.items.count <= ForumSearchParameters.pageSize else {
                throw LiftRankServiceError.server("Discussion search returned too many results. Try again.")
            }
            let identifiers = result.items.compactMap(\.id)
            guard identifiers.count == result.items.count, Set(identifiers).count == identifiers.count else {
                return restart
            }
            guard !identifiers.isEmpty else {
                return ForumSearchPage(posts: [], nextCursor: nil, restartRequired: false)
            }

            // The search index returns candidates. Read exact rows again under the viewer's access rules.
            var read = database.from("forum_posts")
                .select("id,community_id,gym_id,author_id,kind,title,body,tag,attachments,media_reviewed_at,lift_id,is_pinned,is_locked,created_at,forum_post_votes(user_id,value),forum_comments(count)")
                .is("removed_at", value: nil)
                .is("forum_comments.removed_at", value: nil)
                .in("id", values: identifiers)
            if let communityID { read = read.eq("community_id", value: communityID) }
            let rows: [ForumPostDTO] = try await read.execute().value
            try checkForumSearchViewer(viewerID)
            let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let posts = identifiers.compactMap { byID[$0]?.model(currentUserID: viewerID) }
            guard rows.count == identifiers.count, posts.count == identifiers.count else { return restart }
            return ForumSearchPage(posts: posts, nextCursor: result.nextCursor, restartRequired: false)
        } catch is CancellationError {
            throw CancellationError()
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private static func missingForumSearch(_ error: PostgrestError) -> Bool {
        error.code == "PGRST202" && error.message.range(
            of: #"^Could not find (?:the function )?public\.search_forum_posts_v1\([^)]*\)(?: function)? in the schema cache$"#,
            options: .regularExpression
        ) != nil
    }

    private func checkForumSearchViewer(_ viewerID: UUID) throws {
        try Task.checkCancellation()
        guard client.auth.currentUser?.id == viewerID else { throw LiftRankServiceError.sessionExpired }
    }

    func communities() async throws -> [ForumCommunity] {
        try await communities(database: client.schema("public"))
    }

    func directory(viewerID: UUID) async throws -> (communities: [ForumCommunity], statuses: [UUID: String]) {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            async let groups = communities(database: database)
            async let statuses = communityMembershipStatuses(database: database, viewerID: viewerID)
            return try await (groups, statuses)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private func communities(database: PostgrestClient) async throws -> [ForumCommunity] {
        do {
            let rows: [ForumCommunityDTO] = try await database.from("forum_communities")
                .select("id,slug,name,summary,details,category,visibility,accent_hex")
                .is("archived_at", value: nil)
                .order("category")
                .order("name")
                .execute().value
            return rows.map(\.model)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func joinedCommunityIDs() async throws -> [UUID] {
        do {
            guard let userID = try? await client.auth.session.user.id else { return [] }
            let rows: [ForumMembershipDTO] = try await client.from("forum_memberships")
                .select("community_id,status")
                .eq("user_id", value: userID)
                .in("status", values: ["Joined", "Muted"])
                .execute().value
            return rows.map(\.communityID)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func communityMembershipStatuses() async throws -> [UUID: String] {
        do {
            guard let userID = try? await client.auth.session.user.id else { return [:] }
            let database = try await client.ownerBoundDatabase(ownerID: userID)
            return try await communityMembershipStatuses(database: database, viewerID: userID)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private func communityMembershipStatuses(database: PostgrestClient, viewerID: UUID) async throws -> [UUID: String] {
        let rows: [ForumMembershipDTO] = try await database.from("forum_memberships")
            .select("community_id,status")
            .eq("user_id", value: viewerID)
            .execute().value
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.communityID, $0.status) })
    }

    func watchedPosts(limit: Int, offset: Int, viewerID: UUID) async throws -> [ForumPost] {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            return try await posts(communityID: nil, limit: limit, offset: offset, database: database, userID: viewerID, watchedOnly: true)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func posts(communityID: UUID?, limit: Int, offset: Int) async throws -> [ForumPost] {
        let userID = try? await client.auth.session.user.id
        return try await posts(communityID: communityID, limit: limit, offset: offset, database: client.schema("public"), userID: userID)
    }

    func posts(communityID: UUID?, limit: Int, offset: Int, viewerID: UUID) async throws -> [ForumPost] {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            return try await posts(communityID: communityID, limit: limit, offset: offset, database: database, userID: viewerID)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private func posts(communityID: UUID?, limit: Int, offset: Int, database: PostgrestClient, userID: UUID?, watchedOnly: Bool = false) async throws -> [ForumPost] {
        do {
            let voteSelection = userID == nil ? "" : ",forum_post_votes(user_id,value)"
            let watches = watchedOnly ? ",forum_post_watches!inner(user_id)" : ""
            var query = database.from("forum_posts").select("id,community_id,gym_id,author_id,kind,title,body,tag,attachments,media_reviewed_at,lift_id,is_pinned,is_locked,created_at\(voteSelection),forum_comments(count)\(watches)").is("removed_at", value: nil)
            if watchedOnly, let userID { query = query.eq("forum_post_watches.user_id", value: userID) }
            if let communityID { query = query.eq("community_id", value: communityID) }
            let pageSize = min(max(limit, 1), 100)
            let start = max(offset, 0)
            let rows: [ForumPostDTO] = try await query.order("is_pinned", ascending: false).order("created_at", ascending: false).order("id", ascending: false).range(from: start, to: start + pageSize - 1).execute().value
            return rows.map { $0.model(currentUserID: userID) }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func thread(postID: UUID) async throws -> ForumThread? {
        do {
            let userID = try? await client.auth.session.user.id
            return try await thread(postID: postID, database: client.schema("public"), userID: userID)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func thread(postID: UUID, viewerID: UUID) async throws -> ForumThread? {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            return try await thread(postID: postID, database: database, userID: viewerID)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    private func thread(postID: UUID, database: PostgrestClient, userID: UUID?) async throws -> ForumThread? {
        do {
            let voteSelection = userID == nil ? "" : ",forum_post_votes(user_id,value)"
            let commentVoteSelection = userID == nil ? "" : ",forum_comment_votes(user_id,value)"
            let post: ForumPostDTO = try await database.from("forum_posts").select("id,community_id,gym_id,author_id,kind,title,body,tag,attachments,media_reviewed_at,lift_id,is_pinned,is_locked,created_at\(voteSelection),forum_comments(count)").eq("id", value: postID).is("removed_at", value: nil).single().execute().value
            let pageSize = 500
            var comments: [ForumCommentDTO] = []
            var seenCommentIDs = Set<UUID>()
            var offset = 0
            while true {
                let page: [ForumCommentDTO] = try await database.from("forum_comments")
                    .select("id,post_id,author_id,parent_comment_id,body,created_at\(commentVoteSelection)")
                    .eq("post_id", value: postID)
                    .is("removed_at", value: nil)
                    .order("created_at")
                    .order("id")
                    .range(from: offset, to: offset + pageSize - 1)
                    .execute().value
                // Moderation can shift a page boundary while a thread is loading.
                let previousCount = comments.count
                comments.append(contentsOf: page.filter { seenCommentIDs.insert($0.id).inserted })
                guard page.count == pageSize, comments.count > previousCount else { break }
                offset += pageSize
            }
            var watching = false
            if let userID {
                let watches: [ForumWatchInsert] = try await database.from("forum_post_watches")
                    .select("post_id,user_id").eq("post_id", value: postID).eq("user_id", value: userID).execute().value
                watching = !watches.isEmpty
            }
            return ForumThread(post: post.model(currentUserID: userID), comments: comments.map { $0.model(currentUserID: userID) }, isWatching: watching)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func join(communityID: UUID, requestNote: String) async throws -> String {
        do { return try await client.rpc("join_forum_community", params: JoinForumParameters(targetCommunityID: communityID, requestNote: String(requestNote.prefix(1000)))).execute().value }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func leave(communityID: UUID) async throws {
        do { try await client.rpc("leave_forum_community", params: ["target_community_id": communityID]).execute() }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func setMembership(communityID: UUID, joined: Bool, viewerID: UUID) async throws -> String {
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            if joined {
                return try await database.rpc(
                    "join_forum_community",
                    params: JoinForumParameters(targetCommunityID: communityID, requestNote: "")
                ).execute().value
            }
            try await database.rpc("leave_forum_community", params: ["target_community_id": communityID]).execute()
            return "Left"
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func createPost(_ draft: ForumPostDraft) async throws -> ForumPost {
        var uploadedPath: String?
        do {
            let user = try await client.auth.session.user
            let selection = "id,community_id,gym_id,author_id,kind,title,body,tag,attachments,media_reviewed_at,lift_id,is_pinned,is_locked,created_at,forum_post_votes(user_id,value),forum_comments(count)"
            let existing: [ForumPostDTO] = try await client.from("forum_posts").select(selection)
                .eq("id", value: draft.id).eq("author_id", value: user.id).execute().value
            if let post = existing.first { return post.model(currentUserID: user.id) }

            var attachments: [ForumAttachment] = []
            if let media = draft.media {
                let size = try media.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0, size <= (media.kind == .photo ? 10 : 50) * 1_024 * 1_024 else {
                    throw LiftRankServiceError.invalidInput("Choose a photo under 10 MB or a video under 50 MB.")
                }
                let name = media.fileURL.deletingPathExtension().lastPathComponent.lowercased()
                let path = "\(user.id.uuidString.lowercased())/\(draft.id.uuidString.lowercased())/\(name).\(media.kind == .photo ? "jpg" : "mp4")"
                try await client.storage.from("forum-media").upload(path, fileURL: media.fileURL,
                    options: FileOptions(cacheControl: "3600", contentType: media.contentType, upsert: true))
                uploadedPath = path
                attachments = [ForumAttachment(kind: media.kind, storagePath: path)]
            }
            let inserted: ForumPostDTO = try await client.from("forum_posts").insert(ForumPostInsert(id: draft.id, communityID: draft.communityID, authorID: user.id, kind: draft.kind, title: String(draft.title.prefix(180)), body: String(draft.body.prefix(10000)), tag: draft.tag, liftID: draft.liftID, attachments: attachments)).select(selection).single().execute().value
            return inserted.model(currentUserID: user.id)
        } catch {
            if let uploadedPath {
                // RLS permits cleanup only while no post references the file.
                _ = try? await client.storage.from("forum-media").remove(paths: [uploadedPath])
            }
            throw SupabaseServiceErrorMapper.map(error)
        }
    }

    func mediaURL(for attachment: ForumAttachment) async throws -> URL {
        do {
            return try await client.storage.from("forum-media").createSignedURL(path: attachment.storagePath, expiresIn: 120)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func createComment(postID: UUID, body: String, parentCommentID: UUID?) async throws -> ForumComment {
        do {
            let user = try await client.auth.session.user
            let inserted: ForumCommentDTO = try await client.from("forum_comments").insert(ForumCommentInsert(id: UUID(), postID: postID, authorID: user.id, parentCommentID: parentCommentID, body: String(body.prefix(5000)))).select("id,post_id,author_id,parent_comment_id,body,created_at,forum_comment_votes(user_id,value)").single().execute().value
            return inserted.model(currentUserID: user.id)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func updatePost(postID: UUID, title: String, body: String) async throws -> ForumPost {
        do {
            let user = try await client.auth.session.user
            let updated: ForumPostDTO = try await client.from("forum_posts")
                .update(ForumPostContentUpdate(title: String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(180)), body: String(body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(10000))))
                .eq("id", value: postID)
                .eq("author_id", value: user.id)
                .is("removed_at", value: nil)
                .select("id,community_id,gym_id,author_id,kind,title,body,tag,attachments,media_reviewed_at,lift_id,is_pinned,is_locked,created_at,forum_post_votes(user_id,value),forum_comments(count)")
                .single().execute().value
            return updated.model(currentUserID: user.id)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func updateComment(commentID: UUID, body: String) async throws -> ForumComment {
        do {
            let user = try await client.auth.session.user
            let updated: ForumCommentDTO = try await client.from("forum_comments")
                .update(ForumCommentContentUpdate(body: String(body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(5000))))
                .eq("id", value: commentID)
                .eq("author_id", value: user.id)
                .is("removed_at", value: nil)
                .select("id,post_id,author_id,parent_comment_id,body,created_at,forum_comment_votes(user_id,value)")
                .single().execute().value
            return updated.model(currentUserID: user.id)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func deletePost(postID: UUID) async throws {
        do { try await client.rpc("delete_own_forum_post", params: ["target_post_id": postID]).execute() }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func deleteComment(commentID: UUID) async throws {
        do { try await client.rpc("delete_own_forum_comment", params: ["target_comment_id": commentID]).execute() }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func vote(postID: UUID, value: Int?) async throws {
        do {
            let user = try await client.auth.session.user
            if let value { try await client.from("forum_post_votes").upsert(ForumVoteInsert(postID: postID, userID: user.id, value: value == -1 ? -1 : 1), onConflict: "post_id,user_id").execute() }
            else { try await client.from("forum_post_votes").delete().eq("post_id", value: postID).eq("user_id", value: user.id).execute() }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func vote(commentID: UUID, value: Int?) async throws {
        do {
            let user = try await client.auth.session.user
            if let value {
                try await client.from("forum_comment_votes").upsert(ForumCommentVoteInsert(commentID: commentID, userID: user.id, value: value == -1 ? -1 : 1), onConflict: "comment_id,user_id").execute()
            } else {
                try await client.from("forum_comment_votes").delete().eq("comment_id", value: commentID).eq("user_id", value: user.id).execute()
            }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func watch(postID: UUID, watched: Bool) async throws {
        do {
            let user = try await client.auth.session.user
            if watched { try await client.from("forum_post_watches").upsert(ForumWatchInsert(postID: postID, userID: user.id), onConflict: "post_id,user_id").execute() }
            else { try await client.from("forum_post_watches").delete().eq("post_id", value: postID).eq("user_id", value: user.id).execute() }
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func report(targetType: String, targetID: UUID, communityID: UUID?, reason: String, note: String) async throws {
        do {
            let user = try await client.auth.session.user
            try await client.from("forum_reports").insert(ForumReportInsert(id: UUID(), communityID: communityID, targetType: targetType, targetID: targetID, reporterID: user.id, reason: String(reason.prefix(80)), note: String(note.prefix(1000)))).execute()
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func reports() async throws -> [ForumReport] {
        do {
            let rows: [ForumReportDTO] = try await client.from("forum_reports").select("id,community_id,target_type,target_id,reason,note,created_at").eq("status", value: "Open").order("created_at").execute().value
            return rows.map(\.model)
        } catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func isAdministrator() async throws -> Bool {
        guard client.auth.currentSession != nil else { return false }
        do { return try await client.rpc("is_admin").execute().value }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }

    func moderate(postID: UUID, action: String, reason: String) async throws {
        do { try await client.rpc("moderate_forum_post", params: ModerateForumParameters(targetPostID: postID, action: String(action.prefix(40)), reason: String(reason.prefix(1000)))).execute() }
        catch { throw SupabaseServiceErrorMapper.map(error) }
    }
}

extension SupabaseForumService {
    func followingFeed(viewerID: UUID, cursor: FollowingFeedCursor?) async throws -> FollowingFeedPage {
        let function = "get_following_feed_v1"
        do {
            let database = try await client.ownerBoundDatabase(ownerID: viewerID)
            let response: FollowingFeedResponseDTO = try await database.rpc(
                function, params: FollowingFeedParameters(cursor: cursor)
            ).execute().value
            try Task.checkCancellation()
            guard client.auth.currentSession?.user.id == viewerID else { throw LiftRankServiceError.sessionExpired }
            return try response.page(viewerID: viewerID, previous: cursor)
        } catch {
            try Task.checkCancellation()
            guard client.auth.currentSession?.user.id == viewerID else { throw LiftRankServiceError.sessionExpired }
            if let error = error as? PostgrestError, error.code == "PGRST202",
               error.message.range(
                   of: #"^Could not find (?:the function )?public\.get_following_feed_v1\([^)]*\)(?: function)? in the schema cache$"#,
                   options: .regularExpression
               ) != nil {
                throw FollowingFeedUnavailable.readerMissing
            }
            throw SupabaseServiceErrorMapper.map(error)
        }
    }
}

private struct FollowingFeedParameters: Encodable {
    let cursor: FollowingFeedCursor?

    enum CodingKeys: String, CodingKey {
        case size = "page_size", cursor = "page_cursor"
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(FollowingFeedResponseDTO.pageSize, forKey: .size)
        try values.encode(cursor, forKey: .cursor)
    }
}

struct FollowingFeedResponseDTO: Decodable {
    fileprivate static let pageSize = 25
    private let items: [Event]
    private let nextCursor: FollowingFeedCursor?
    private let restartRequired: Bool

    enum CodingKeys: String, CodingKey {
        case items
        case nextCursor = "next_cursor"
        case restartRequired = "restart_required"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        items = try fields.decode([Event].self, forKey: .items)
        nextCursor = try fields.decode(FollowingFeedCursor?.self, forKey: .nextCursor)
        restartRequired = try fields.decode(Bool.self, forKey: .restartRequired)
    }

    func page(viewerID: UUID, previous: FollowingFeedCursor?) throws -> FollowingFeedPage {
        guard items.count <= Self.pageSize,
              !restartRequired || (previous != nil && items.isEmpty && nextCursor == nil) else {
            throw Self.invalidPage
        }
        let epoch = try (previous ?? nextCursor).map { try Self.position($0.asOf, id: "~") }
        var prior = try previous.map(Self.cursorPosition)
        var ids = Set<String>()
        var events: [FollowingFeedEvent] = []
        for item in items {
            let position = try Self.position(item.occurredAt, id: item.id)
            guard ids.insert(item.id).inserted, prior.map({ position < $0 }) ?? true,
                  epoch.map({ position <= $0 }) ?? true else { throw Self.invalidPage }
            events.append(try item.event(viewerID: viewerID, date: position.date))
            prior = position
        }
        if let nextCursor {
            guard items.count == Self.pageSize, try Self.cursorPosition(nextCursor) == prior,
                  nextCursor.occurredAt == items.last?.occurredAt,
                  previous.map({ $0.scope == nextCursor.scope && $0.asOf == nextCursor.asOf }) ?? true else {
                throw Self.invalidPage
            }
        }
        return FollowingFeedPage(items: events, nextCursor: nextCursor, restartRequired: restartRequired)
    }

    private static var invalidPage: LiftRankServiceError { .server("Following could not be read. Try again.") }

    private struct Position: Comparable {
        let second: Date
        let microsecond: Int
        let id: String

        var date: Date { second.addingTimeInterval(Double(microsecond) / 1_000_000) }

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.second, lhs.microsecond, lhs.id) < (rhs.second, rhs.microsecond, rhs.id)
        }
    }

    private static func position(_ timestamp: String, id: String) throws -> Position {
        guard timestamp.range(
            of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,6})?(Z|[+-][0-9]{2}:[0-9]{2})$"#,
            options: .regularExpression
        ) != nil else { throw invalidPage }
        let suffix = timestamp.dropFirst(19)
        let fraction = suffix.first == "." ? suffix.dropFirst().prefix(while: \.isNumber) : Substring()
        let offset = fraction.isEmpty ? suffix : suffix.dropFirst(fraction.count + 1)
        guard let second = try? Date.ISO8601FormatStyle().parse(String(timestamp.prefix(19)) + offset) else {
            throw invalidPage
        }
        let microsecond = Int(fraction.padding(toLength: 6, withPad: "0", startingAt: 0)) ?? 0
        return Position(second: second, microsecond: microsecond, id: id)
    }

    private static func cursorPosition(_ cursor: FollowingFeedCursor) throws -> Position {
        let eventID = cursor.id.split(separator: ":", omittingEmptySubsequences: false)
        guard cursor.scope.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) != nil,
              eventID.count == 2, ["discussion", "lift", "workout-share"].contains(String(eventID[0])),
              canonicalID(String(eventID[1])) != nil else { throw invalidPage }
        let cutoff = try position(cursor.asOf, id: "~")
        let result = try position(cursor.occurredAt, id: cursor.id)
        guard result <= cutoff else { throw invalidPage }
        return result
    }

    private static func canonicalID(_ raw: String) -> UUID? {
        guard let id = UUID(uuidString: raw), id.uuidString.lowercased() == raw else { return nil }
        return id
    }

    private struct Event: Decodable {
        struct Destination: Decodable {
            let kind: Kind
            let id: String
            enum Kind: String, Decodable { case discussion, lift, athlete }
        }

        let id: String
        let source: FollowingFeedEvent.Source
        let sourceID: String
        let actorID: String
        let actorName: String
        let occurredAt: String
        let kind: String
        let audience: FollowingFeedEvent.Audience
        let reasons: [String]
        let communityID: String?
        let title: String
        let destination: Destination
        let proof: FollowingFeedEvent.Proof?
        let suppression: String

        enum CodingKeys: String, CodingKey {
            case id, source, kind, audience, reasons, title, destination, suppression
            case sourceID = "source_id", actorID = "actor_id", actorName = "actor_name"
            case occurredAt = "occurred_at", communityID = "community_id", proof = "proof_status"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            source = try fields.decode(FollowingFeedEvent.Source.self, forKey: .source)
            sourceID = try fields.decode(String.self, forKey: .sourceID)
            actorID = try fields.decode(String.self, forKey: .actorID)
            actorName = try fields.decode(String.self, forKey: .actorName)
            occurredAt = try fields.decode(String.self, forKey: .occurredAt)
            kind = try fields.decode(String.self, forKey: .kind)
            audience = try fields.decode(FollowingFeedEvent.Audience.self, forKey: .audience)
            reasons = try fields.decode([String].self, forKey: .reasons)
            communityID = try fields.decode(String?.self, forKey: .communityID)
            title = try fields.decode(String.self, forKey: .title)
            destination = try fields.decode(Destination.self, forKey: .destination)
            proof = try fields.decode(FollowingFeedEvent.Proof?.self, forKey: .proof)
            suppression = try fields.decode(String.self, forKey: .suppression)
        }

        func event(viewerID: UUID, date: Date) throws -> FollowingFeedEvent {
            let actorName = actorName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let sourceID = canonicalID(sourceID), let actorID = canonicalID(actorID),
                  !actorName.isEmpty, suppression == "eligible" else { throw invalidPage }
            let athleteLink = destination.kind == .athlete && destination.id == self.actorID
            let target: FollowingFeedEvent.Destination
            let group: UUID?
            let prefix: String
            switch source {
            case .discussion:
                guard let communityID = communityID.flatMap(canonicalID),
                      kind == "discussion_posted", reasons == ["joined_community"], audience == .community,
                      proof == nil, destination.kind == .discussion, destination.id == self.sourceID else { throw invalidPage }
                group = communityID
                target = .discussion(sourceID)
                prefix = "discussion"
            case .lift:
                let liftLink = audience == .public && destination.kind == .lift && destination.id == self.sourceID
                guard actorID != viewerID, communityID == nil, kind == "top_lift", reasons == ["friend"],
                      [.public, .friends].contains(audience), proof != nil, liftLink || athleteLink else { throw invalidPage }
                group = nil
                target = liftLink ? .lift(sourceID) : .athlete(actorID)
                prefix = "lift"
            case .workoutShare:
                guard actorID != viewerID, communityID == nil, kind == "workout_shared", reasons == ["friend"],
                      [.public, .friends, .gym].contains(audience), proof == nil, athleteLink else { throw invalidPage }
                group = nil
                target = .athlete(actorID)
                prefix = "workout-share"
            }
            guard id == "\(prefix):\(self.sourceID)" else { throw invalidPage }
            return FollowingFeedEvent(id: id, source: source, actorID: actorID, actorName: actorName,
                                      occurredAt: date, audience: audience, communityID: group,
                                      title: title.trimmingCharacters(in: .whitespacesAndNewlines), destination: target, proof: proof)
        }
    }
}
