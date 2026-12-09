// -*- mode: Bluespec; -*-

/**
 * Formal state-machine specification of the Windows host file-capability model,
 * handle table, scoped folder operations, Save As export binding, and persisted
 * folder bookmarks in `host/src/effects/{files,folders,folder_write,bookmarks,pickers}.rs`,
 * `host/src/rooted.rs`, and `host/src/effects.rs`.
 *
 * Scope & Fidelity Notes:
 * - Models the process-global file capability table (`files.rs`, backed by
 *   `host-handles`) with scaled capacity `MAX_HANDLES = 4` (4096 in Rust),
 *   generation-tagged token allocation (`host-handles::token`), in-flight
 *   handle-slot reservation (`HandleReservation`) for mutating folder writes,
 *   queued `Event::Files` delivery/discard (`FileHandles::drop`), and deferred
 *   Roc box reclamation (`roc_dealloc` -> owner-published retire and reap).
 * - Models a bounded Windows filesystem tree containing a primary granted root,
 *   a nested subdirectory, regular files, absent creation targets, a directory
 *   junction and file symlink (reparse points), a multi-link (hard-linked) file,
 *   and an ungranted sibling root outside the granted subtree.
 * - Models scoped folder listing with exclusive cursor pagination, scoped
 *   traversal and writes with `ConflictPolicy` (`Overwrite` vs `FailIfExists`),
 *   two-phase Save As binding with TOCTOU refusal (late arrival, hard-link
 *   addition, parent directory replacement), and persisted folder bookmarks.
 */
module file_capabilities {
  // =========================================================================
  // 1. Types & Constants
  // =========================================================================

  /// Mirrors `MAX_HANDLES: usize = 4096` (`host/src/effects/files.rs`).
  /// Scaled to 4 so short traces hit handle exhaustion, refusal, and reclaim.
  pure val MAX_HANDLES: int = 4

  /// Mirrors `MAX_RESULTS: usize = 256` (`host/src/effects/folders.rs`).
  pure val MAX_LIST_LIMIT: int = 3

  /// Sentinel for nodes with no parent directory (filesystem roots).
  pure val NO_NODE: int = 0

  /// Bounded filesystem node identifiers.
  /// Subtree A (`C:\ProjectA`):
  pure val ROOT_A: int = 1
  pure val SUB_DIR: int = 2
  pure val NEW_DIR: int = 3
  pure val FILE_A1: int = 4
  pure val FILE_A2: int = 5
  pure val SUB_FILE1: int = 6
  pure val SUB_FILE2: int = 7
  pure val REPARSE_DIR: int = 8
  pure val REPARSE_FILE: int = 9
  pure val HARDLINK_FILE: int = 10
  /// Ungranted sibling subtree B (`C:\OutsideB`):
  pure val ROOT_B: int = 11
  pure val OUTSIDE_FILE: int = 12

  pure val ALL_NODES: Set[int] = Set(
    ROOT_A, SUB_DIR, NEW_DIR, FILE_A1, FILE_A2,
    SUB_FILE1, SUB_FILE2, REPARSE_DIR, REPARSE_FILE,
    HARDLINK_FILE, ROOT_B, OUTSIDE_FILE
  )

  /// Non-zero file content version tags for write/copy/overwrite payloads.
  pure val PAYLOADS: Set[int] = Set(10, 20, 30)

  /// Directory listing page-size limits to explore.
  pure val LIST_LIMITS: Set[int] = Set(1, 2, 3)

  /// Directory listing pagination cursors (`0` = start of directory).
  pure val LIST_CURSORS: Set[int] = Set(0, 1, 2, 3, 4, 5, 6, 7)

  /// Bounded stale/invalid handle IDs probed in random simulation.
  pure val PROBE_HANDLES: Set[int] = Set(0, 1, 2, 3, 4, 5, 6)

  /// Bounded bookmark IDs probed in random simulation.
  pure val PROBE_BOOKMARKS: Set[int] = Set(0, 1, 2, 3)

  /// Filesystem object kind (`GetFileType` + `FILE_ATTRIBUTE_*`).
  type NodeKind =
    | Absent
    | RegularFile
    | Directory
    | ReparsePoint

  /// State of a single filesystem path slot.
  type FsNode = {
    kind: NodeKind,
    content: int,
    linkCount: int,
    objectId: int,
  }

  /// Relative path supplied to scoped `Folder` operations (`folders.rs`, `folder_write.rs`).
  /// - `RelValid(node)`: syntactically valid relative path naming `node`
  ///   (still checked against the folder's granted subtree and reparse points).
  /// - `RelTraversal`: path containing `..` or `.` segments.
  /// - `RelInvalidSyntax`: reserved device name (`CON`, `NUL`), ADS (`:`),
  ///   leading separator, control character, or trailing dot/space.
  type RelPath =
    | RelValid(int)
    | RelTraversal
    | RelInvalidSyntax

  /// Absolute path supplied to desktop direct-open operations (`bookmarks::validate_path`).
  type DirectPath =
    | PathNode(int)
    | PathInvalid

  /// Mirrors `overwrite: bool` in `host/src/effects/folder_write.rs`.
  type ConflictPolicy =
    | Overwrite
    | FailIfExists

  /// Capability kind stored in `files::Entry`.
  type HandleKind =
    | FileHandle
    | FolderHandle

  /// Live file handle entries (`host/src/effects/files.rs`, backed by `host-handles`).
  type HandleEntry = {
    kind: HandleKind,
    node: int,
    objectId: int,
    grantedRoot: int,
    fromBookmark: bool,
  }

  /// Two-phase Save As destination bound during `IFileDialogEvents::OnFileOk`
  /// (`pickers::Destination`).
  type PendingSave =
    | NoSave
    | SaveExisting({ targetNode: int, parentNode: int, parentObjId: int, srcContent: int })
    | SaveNew({ targetNode: int, parentNode: int, parentObjId: int, srcContent: int })

  /// Classification of the most recent step for invariant checking.
  type OpOutcome =
    | OpOk
    | OpDenied
    | OpCanceled
    | OpEnv

  // =========================================================================
  // 2. State Variables (grounded in `files.rs`, `bookmarks.rs`, `pickers.rs`)
  // =========================================================================

  /// Modelled filesystem tree indexed by `NodeId`.
  var fs: int -> FsNode

  /// Live file handles in the `host-handles` table (`host/src/effects/files.rs`).
  var handles: int -> HandleEntry

  /// Monotonic handle id counter (models generation-tagged tokens in `host-handles`).
  var nextHandleId: int

  /// Boxes dropped by Roc awaiting owner publication and reaper cleanup.
  var releasedQueue: Set[int]

  /// `Event::Files` queued in `App.incoming` holding `FileHandles` prior to delivery.
  var pendingEvents: List[Set[int]]

  /// Handles currently boxed and owned by Roc (`host/src/effects/files.rs`).
  var rocOwnedHandles: Set[int]

  /// Slots reserved by in-flight handle-minting writes (`HandleReservation`).
  var reservedSlots: int

  /// Handle tokens already reclaimed or discarded (never valid again).
  var revokedHandles: Set[int]

  /// `bookmarks::Store.entries` mapping bookmark token ID -> granted folder `NodeId`.
  var bookmarks: int -> int

  /// Next bookmark token identifier.
  var nextBookmarkId: int

  /// Folder `NodeId`s for which a live folder capability handle has been granted.
  var grantedFolders: Set[int]

  /// Active Save As `pickers::Destination` between `bind` and `open` + `write_range`.
  var pendingSave: PendingSave

  /// Monotonic filesystem object identity counter for external directory replacement.
  var nextObjId: int

  // --- Ghost / Specification Observers for Invariants & Witnesses ----------

  /// Cumulative handles minted into `handles`.
  var totalMinted: int

  /// Cumulative handles reclaimed from `handles` (via release, discard, or shutdown).
  var totalReclaimed: int

  /// Outcome classification of the last executed action.
  var lastOutcome: OpOutcome

  /// Whether the most recent action changed `fs` or live handle count.
  var lastFsChanged: bool
  var lastHandleCountChanged: bool

  /// Last directory listing result count and flags (`bit 0`: truncated, `bit 1`: skipped).
  var lastListCount: int
  var lastListFlags: int

  /// Ghost violation flags (all must remain `false` in every reachable state).
  var scopedAuthorityViolation: bool
  var conflictPolicyViolation: bool
  var staleHandleAccessViolation: bool
  var bookmarkViolation: bool

  // =========================================================================
  // 3. Pure Helper Definitions
  // =========================================================================

  /// Static parent directory of each modelled path slot.
  pure def parentOf(n: int): int =
    if (n == ROOT_A or n == ROOT_B) NO_NODE
    else if (n == SUB_FILE1 or n == SUB_FILE2) SUB_DIR
    else if (n == OUTSIDE_FILE) ROOT_B
    else ROOT_A

  /// Direct children of a directory in deterministic UTF-16 name sort order.
  pure def orderedChildrenOf(dir: int): List[int] =
    if (dir == ROOT_A)
      List(FILE_A1, FILE_A2, HARDLINK_FILE, NEW_DIR, REPARSE_DIR, REPARSE_FILE, SUB_DIR)
    else if (dir == SUB_DIR)
      List(SUB_FILE1, SUB_FILE2)
    else if (dir == ROOT_B)
      List(OUTSIDE_FILE)
    else
      List()

  /// Deterministic name-order cursor rank for pagination (`after` cursor).
  pure def nameRank(n: int): int =
    if (n == FILE_A1) 1
    else if (n == FILE_A2) 2
    else if (n == HARDLINK_FILE) 3
    else if (n == NEW_DIR) 4
    else if (n == REPARSE_DIR) 5
    else if (n == REPARSE_FILE) 6
    else if (n == SUB_DIR) 7
    else if (n == SUB_FILE1) 1
    else if (n == SUB_FILE2) 2
    else if (n == OUTSIDE_FILE) 1
    else 0

  /// True iff `node` is strictly beneath `ancestor` in the directory hierarchy.
  pure def isStrictDescendant(node: int, ancestor: int): bool =
    parentOf(node) == ancestor
      or (parentOf(node) != NO_NODE and parentOf(parentOf(node)) == ancestor)

  /// True iff `node` is equal to or inside `root`'s subtree.
  pure def isWithinSubtree(node: int, root: int): bool =
    node == root or isStrictDescendant(node, root)

  /// True iff every intermediate directory between `base` and `node` exists and
  /// is a regular non-reparse `Directory` (`folders.rs`, `folder_write::navigate_parents`).
  pure def parentsNavigable(node: int, base: int, curFs: int -> FsNode): bool =
    if (parentOf(node) == base)
      true
    else if (parentOf(node) != NO_NODE and parentOf(parentOf(node)) == base)
      curFs.get(parentOf(node)).kind == Directory
    else
      false

  /// True iff intermediate directories between `base` and `node` can be navigated
  /// or created by `create_dir` (absent or ordinary `Directory`, never file/reparse).
  pure def parentsCreatable(node: int, base: int, curFs: int -> FsNode): bool =
    if (parentOf(node) == base)
      true
    else if (parentOf(node) != NO_NODE and parentOf(parentOf(node)) == base)
      curFs.get(parentOf(node)).kind == Directory
        or curFs.get(parentOf(node)).kind == Absent
    else
      false

  /// Remaining handle-table slots (`files::remaining_handles`).
  val remainingHandles: int =
    MAX_HANDLES - (handles.keys().size() + reservedSlots)

  /// True iff handle `h` is currently boxed/owned by Roc and live in the handle table.
  def isLiveHandle(h: int): bool =
    h.in(handles.keys()) and h.in(rocOwnedHandles) and not(h.in(releasedQueue))

  /// True iff handle `h` is a live `FolderHandle`.
  def isLiveFolderHandle(h: int): bool =
    isLiveHandle(h) and handles.get(h).kind == FolderHandle

  /// True iff handle `h` is a live `FileHandle`.
  def isLiveFileHandle(h: int): bool =
    isLiveHandle(h) and handles.get(h).kind == FileHandle

  /// Direct children of `base` eligible for listing (`folders::candidates`).
  pure def eligibleListChildren(
    base: int,
    includeDirs: bool,
    afterCursor: int,
    curFs: int -> FsNode
  ): List[int] =
    orderedChildrenOf(base).select(n =>
      val entry = curFs.get(n)
      and {
        nameRank(n) > afterCursor,
        entry.kind != Absent,
        entry.kind != ReparsePoint,
        entry.kind == RegularFile or (includeDirs and entry.kind == Directory),
      }
    )

  /// True iff any non-absent direct child after `afterCursor` is a reparse point
  /// (sets issue flag bit 1 in `folders::candidates`).
  pure def hasSkippedReparseChild(
    base: int,
    afterCursor: int,
    curFs: int -> FsNode
  ): bool =
    orderedChildrenOf(base).select(n =>
      nameRank(n) > afterCursor and curFs.get(n).kind == ReparsePoint
    ).length() > 0

  /// Take the first `k` elements of a list.
  pure def takePrefix(xs: List[int], k: int): List[int] =
    if (k <= 0) List()
    else if (k >= xs.length()) xs
    else xs.slice(0, k)

  /// Insert a list of newly opened child entries into `handles` with consecutive IDs.
  pure def insertBatchHandles(
    baseHandles: int -> HandleEntry,
    startId: int,
    nodes: List[int],
    grantedRoot: int,
    curFs: int -> FsNode
  ): int -> HandleEntry =
    nodes.indices().fold(baseHandles, (acc, i) =>
      val n = nodes[i]
      val nodeState = curFs.get(n)
      val hKind = if (nodeState.kind == Directory) FolderHandle else FileHandle
      acc.put(startId + i, {
        kind: hKind,
        node: n,
        objectId: nodeState.objectId,
        grantedRoot: if (hKind == FolderHandle) n else grantedRoot,
        fromBookmark: false,
      })
    )

  /// Set of consecutive handle IDs `[startId, startId + count)`.
  pure def freshIdSet(startId: int, count: int): Set[int] =
    if (count <= 0) Set()
    else 0.to(count - 1).map(i => startId + i)

  /// Folder nodes present in a list of child nodes (for updating `grantedFolders`).
  pure def folderNodesIn(nodes: List[int], curFs: int -> FsNode): Set[int] =
    nodes.indices().fold(Set(), (acc, i) =>
      val n = nodes[i]
      if (curFs.get(n).kind == Directory) acc.union(Set(n)) else acc
    )

  /// Union of all handle IDs currently queued in `pendingEvents`.
  pure def allPendingEventHandles(events: List[Set[int]]): Set[int] =
    events.indices().fold(Set(), (acc, i) => acc.union(events[i]))

  /// Look up whether a folder node already has a persisted bookmark (`Store::bookmark`).
  pure def hasBookmarkForNode(bms: int -> int, targetNode: int): bool =
    bms.keys().exists(k => bms.get(k) == targetNode)

  /// Initial filesystem state with ordinary dirs/files, reparse points, a hard-linked
  /// file, absent slots for creation, and an ungranted sibling root.
  pure val INIT_FS: int -> FsNode = Map(
    ROOT_A        -> { kind: Directory,    content: 0,  linkCount: 1, objectId: 101 },
    SUB_DIR       -> { kind: Directory,    content: 0,  linkCount: 1, objectId: 102 },
    NEW_DIR       -> { kind: Absent,       content: 0,  linkCount: 0, objectId: 103 },
    FILE_A1       -> { kind: RegularFile,  content: 1,  linkCount: 1, objectId: 104 },
    FILE_A2       -> { kind: Absent,       content: 0,  linkCount: 0, objectId: 105 },
    SUB_FILE1     -> { kind: RegularFile,  content: 2,  linkCount: 1, objectId: 106 },
    SUB_FILE2     -> { kind: Absent,       content: 0,  linkCount: 0, objectId: 107 },
    REPARSE_DIR   -> { kind: ReparsePoint, content: 0,  linkCount: 1, objectId: 108 },
    REPARSE_FILE  -> { kind: ReparsePoint, content: 0,  linkCount: 1, objectId: 109 },
    HARDLINK_FILE -> { kind: RegularFile,  content: 7,  linkCount: 2, objectId: 110 },
    ROOT_B        -> { kind: Directory,    content: 0,  linkCount: 1, objectId: 111 },
    OUTSIDE_FILE  -> { kind: RegularFile,  content: 99, linkCount: 1, objectId: 112 }
  )

  /// Set of relative path inputs explored in random simulation.
  pure val REL_PATH_INPUTS: Set[RelPath] = Set(
    RelTraversal,
    RelInvalidSyntax,
    RelValid(SUB_DIR),
    RelValid(NEW_DIR),
    RelValid(FILE_A1),
    RelValid(FILE_A2),
    RelValid(SUB_FILE1),
    RelValid(SUB_FILE2),
    RelValid(REPARSE_DIR),
    RelValid(REPARSE_FILE),
    RelValid(HARDLINK_FILE),
    RelValid(OUTSIDE_FILE)
  )

  /// Set of direct path inputs explored in random simulation.
  pure val DIRECT_PATH_INPUTS: Set[DirectPath] = Set(
    PathInvalid,
    PathNode(ROOT_A),
    PathNode(SUB_DIR),
    PathNode(FILE_A1),
    PathNode(REPARSE_DIR),
    PathNode(REPARSE_FILE),
    PathNode(NEW_DIR)
  )

  // =========================================================================
  // 4. Actions
  // =========================================================================

  /// Initial clean host state before any capabilities are granted.
  action init: bool = all {
    fs' = INIT_FS,
    handles' = Map(),
    nextHandleId' = 1,
    releasedQueue' = Set(),
    pendingEvents' = List(),
    rocOwnedHandles' = Set(),
    reservedSlots' = 0,
    revokedHandles' = Set(),
    bookmarks' = Map(),
    nextBookmarkId' = 1,
    grantedFolders' = Set(),
    pendingSave' = NoSave,
    nextObjId' = 200,
    totalMinted' = 0,
    totalReclaimed' = 0,
    lastOutcome' = OpOk,
    lastFsChanged' = false,
    lastHandleCountChanged' = false,
    lastListCount' = 0,
    lastListFlags' = 0,
    scopedAuthorityViolation' = false,
    conflictPolicyViolation' = false,
    staleHandleAccessViolation' = false,
    bookmarkViolation' = false,
  }

  /// Helper recording a clean refusal/denial with no filesystem or handle mutation.
  action denyNoOp: bool = all {
    fs' = fs,
    handles' = handles,
    nextHandleId' = nextHandleId,
    releasedQueue' = releasedQueue,
    pendingEvents' = pendingEvents,
    rocOwnedHandles' = rocOwnedHandles,
    reservedSlots' = reservedSlots,
    revokedHandles' = revokedHandles,
    bookmarks' = bookmarks,
    nextBookmarkId' = nextBookmarkId,
    grantedFolders' = grantedFolders,
    pendingSave' = pendingSave,
    nextObjId' = nextObjId,
    totalMinted' = totalMinted,
    totalReclaimed' = totalReclaimed,
    lastOutcome' = OpDenied,
    lastFsChanged' = false,
    lastHandleCountChanged' = false,
    lastListCount' = lastListCount,
    lastListFlags' = lastListFlags,
    scopedAuthorityViolation' = scopedAuthorityViolation,
    conflictPolicyViolation' = conflictPolicyViolation,
    staleHandleAccessViolation' = staleHandleAccessViolation,
    bookmarkViolation' = bookmarkViolation,
  }

  /// Helper minting one fresh capability handle and queuing an `Event::Files`.
  action mintSingleHandle(
    nextFs: int -> FsNode,
    hKind: HandleKind,
    node: int,
    grantedRoot: int,
    fromBm: bool,
    scopeViol: bool,
    conflictViol: bool,
    staleViol: bool,
    bmViol: bool
  ): bool = {
    val newId = nextHandleId
    val nodeState = nextFs.get(node)
    val entry: HandleEntry = {
      kind: hKind,
      node: node,
      objectId: nodeState.objectId,
      grantedRoot: grantedRoot,
      fromBookmark: fromBm,
    }
    all {
      fs' = nextFs,
      handles' = handles.put(newId, entry),
      nextHandleId' = nextHandleId + 1,
      releasedQueue' = releasedQueue,
      pendingEvents' = pendingEvents.append(Set(newId)),
      rocOwnedHandles' = rocOwnedHandles,
      reservedSlots' = reservedSlots,
      revokedHandles' = revokedHandles,
      bookmarks' = bookmarks,
      nextBookmarkId' = nextBookmarkId,
      grantedFolders' =
        if (hKind == FolderHandle) grantedFolders.union(Set(node))
        else grantedFolders,
      pendingSave' = pendingSave,
      nextObjId' = nextObjId,
      totalMinted' = totalMinted + 1,
      totalReclaimed' = totalReclaimed,
      lastOutcome' = OpOk,
      lastFsChanged' = (nextFs != fs),
      lastHandleCountChanged' = true,
      lastListCount' = lastListCount,
      lastListFlags' = lastListFlags,
      scopedAuthorityViolation' = (scopedAuthorityViolation or scopeViol),
      conflictPolicyViolation' = (conflictPolicyViolation or conflictViol),
      staleHandleAccessViolation' = (staleHandleAccessViolation or staleViol),
      bookmarkViolation' = (bookmarkViolation or bmViol),
    }
  }

  // --- 4a. Picker & Direct Path Handle Minting -----------------------------

  /// User confirms a file in the Common Item Open dialog (`pickers::open` ->
  /// `Entry::open_picked` -> `files::selection_record`). Rejects directories,
  /// absent paths, reparse points, and full handle tables.
  action pickerOpenFile(node: int): bool = all {
    node.in(ALL_NODES),
    if (fs.get(node).kind == RegularFile and remainingHandles >= 1) {
      mintSingleHandle(fs, FileHandle, node, node, false, false, false, false, false)
    } else {
      denyNoOp
    },
  }

  /// User confirms a folder in the Common Item Folder dialog (`pickers::folder` ->
  /// `Entry::for_folder` -> `files::folder_record`). Rejects files, absent paths,
  /// reparse points, and full handle tables.
  action pickerOpenFolder(node: int): bool = all {
    node.in(ALL_NODES),
    if (fs.get(node).kind == Directory and remainingHandles >= 1) {
      mintSingleHandle(fs, FolderHandle, node, node, false, false, false, false, false)
    } else {
      denyNoOp
    },
  }

  /// Direct desktop open folder (`effects.rs` kind 51: `bookmarks::validate_path`
  /// -> `Entry::open_folder_at`). Rejects invalid paths, reparse points, non-dirs,
  /// and handle exhaustion.
  action directOpenFolder(path: DirectPath): bool =
    match path {
      | PathInvalid => denyNoOp
      | PathNode(node) => all {
          node.in(ALL_NODES),
          if (fs.get(node).kind == Directory and remainingHandles >= 1) {
            mintSingleHandle(fs, FolderHandle, node, node, false, false, false, false, false)
          } else {
            denyNoOp
          },
        }
    }

  /// Direct desktop open file (`effects.rs` kind 52: `bookmarks::validate_path`
  /// -> `Entry::open_file_at`). Rejects invalid paths, reparse points, directories,
  /// and handle exhaustion.
  action directOpenFile(path: DirectPath): bool =
    match path {
      | PathInvalid => denyNoOp
      | PathNode(node) => all {
          node.in(ALL_NODES),
          if (fs.get(node).kind == RegularFile and remainingHandles >= 1) {
            mintSingleHandle(fs, FileHandle, node, node, false, false, false, false, false)
          } else {
            denyNoOp
          },
        }
    }

  // --- 4b. Handle Lifecycle & Reclamation ----------------------------------

  /// `App::deliver` hands the front `Event::Files` to `Engine::event` (`abi.rs`),
  /// transferring handle ownership into Roc's boxed `U64` handles.
  action deliverPendingEvent: bool = all {
    pendingEvents.length() > 0,
    val delivered = pendingEvents.head()
    all {
      pendingEvents' = pendingEvents.tail(),
      rocOwnedHandles' = rocOwnedHandles.union(delivered),
      fs' = fs,
      handles' = handles,
      nextHandleId' = nextHandleId,
      releasedQueue' = releasedQueue,
      reservedSlots' = reservedSlots,
      revokedHandles' = revokedHandles,
      bookmarks' = bookmarks,
      nextBookmarkId' = nextBookmarkId,
      grantedFolders' = grantedFolders,
      pendingSave' = pendingSave,
      nextObjId' = nextObjId,
      totalMinted' = totalMinted,
      totalReclaimed' = totalReclaimed,
      lastOutcome' = OpOk,
      lastFsChanged' = false,
      lastHandleCountChanged' = false,
      lastListCount' = lastListCount,
      lastListFlags' = lastListFlags,
      scopedAuthorityViolation' = scopedAuthorityViolation,
      conflictPolicyViolation' = conflictPolicyViolation,
      staleHandleAccessViolation' = staleHandleAccessViolation,
      bookmarkViolation' = bookmarkViolation,
    },
  }

  /// Undelivered `Event::Files` is dropped (send failure or app exit before delivery):
  /// `FileHandles::drop` calls `files::discard_entries` so zero handles leak.
  action dropPendingEvent: bool = all {
    pendingEvents.length() > 0,
    val droppedIds = pendingEvents.head().intersect(handles.keys())
    all {
      pendingEvents' = pendingEvents.tail(),
      rocOwnedHandles' = rocOwnedHandles,
      handles' = handles.keys().exclude(droppedIds).mapBy(k => handles.get(k)),
      releasedQueue' = releasedQueue.exclude(droppedIds),
      revokedHandles' = revokedHandles.union(droppedIds),
      totalReclaimed' = totalReclaimed + droppedIds.size(),
      lastOutcome' = OpCanceled,
      lastFsChanged' = false,
      lastHandleCountChanged' = (droppedIds.size() > 0),
      fs' = fs,
      nextHandleId' = nextHandleId,
      reservedSlots' = reservedSlots,
      bookmarks' = bookmarks,
      nextBookmarkId' = nextBookmarkId,
      grantedFolders' = grantedFolders,
      pendingSave' = pendingSave,
      nextObjId' = nextObjId,
      totalMinted' = totalMinted,
      lastListCount' = lastListCount,
      lastListFlags' = lastListFlags,
      scopedAuthorityViolation' = scopedAuthorityViolation,
      conflictPolicyViolation' = conflictPolicyViolation,
      staleHandleAccessViolation' = staleHandleAccessViolation,
      bookmarkViolation' = bookmarkViolation,
    },
  }

  /// An in-flight folder write acquires a `HandleReservation` (`files::reserve_handle`)
  /// before spawning work, guaranteeing capacity without modifying disk.
  action reserveWriteSlot: bool = all {
    remainingHandles >= 1,
    reservedSlots' = reservedSlots + 1,
    lastOutcome' = OpOk,
    lastFsChanged' = false,
    lastHandleCountChanged' = false,
    fs' = fs,
    handles' = handles,
    nextHandleId' = nextHandleId,
    releasedQueue' = releasedQueue,
    pendingEvents' = pendingEvents,
    rocOwnedHandles' = rocOwnedHandles,
    revokedHandles' = revokedHandles,
    bookmarks' = bookmarks,
    nextBookmarkId' = nextBookmarkId,
    grantedFolders' = grantedFolders,
    pendingSave' = pendingSave,
    nextObjId' = nextObjId,
    totalMinted' = totalMinted,
    totalReclaimed' = totalReclaimed,
    lastListCount' = lastListCount,
    lastListFlags' = lastListFlags,
    scopedAuthorityViolation' = scopedAuthorityViolation,
    conflictPolicyViolation' = conflictPolicyViolation,
    staleHandleAccessViolation' = staleHandleAccessViolation,
    bookmarkViolation' = bookmarkViolation,
  }

  /// An in-flight folder write fails or is cancelled and drops its `HandleReservation`,
  /// releasing the reserved slot back to the file handle table with zero leak.
  action releaseWriteSlot: bool = all {
    reservedSlots > 0,
    reservedSlots' = reservedSlots - 1,
    lastOutcome' = OpCanceled,
    lastFsChanged' = false,
    lastHandleCountChanged' = false,
    fs' = fs,
    handles' = handles,
    nextHandleId' = nextHandleId,
    releasedQueue' = releasedQueue,
    pendingEvents' = pendingEvents,
    rocOwnedHandles' = rocOwnedHandles,
    revokedHandles' = revokedHandles,
    bookmarks' = bookmarks,
    nextBookmarkId' = nextBookmarkId,
    grantedFolders' = grantedFolders,
    pendingSave' = pendingSave,
    nextObjId' = nextObjId,
    totalMinted' = totalMinted,
    totalReclaimed' = totalReclaimed,
    lastListCount' = lastListCount,
    lastListFlags' = lastListFlags,
    scopedAuthorityViolation' = scopedAuthorityViolation,
    conflictPolicyViolation' = conflictPolicyViolation,
    staleHandleAccessViolation' = staleHandleAccessViolation,
    bookmarkViolation' = bookmarkViolation,
  }

  /// Roc drops a live capability box (`roc_dealloc` -> `host-handles` drop):
  /// queues `h` in `releasedQueue` for deferred publication and reclamation.
  action rocReleaseBox(h: int): bool = all {
    isLiveHandle(h),
    not(h.in(allPendingEventHandles(pendingEvents))),
    rocOwnedHandles' = rocOwnedHandles.exclude(Set(h)),
    releasedQueue' = releasedQueue.union(Set(h)),
    fs' = fs,
    handles' = handles,
    nextHandleId' = nextHandleId,
    pendingEvents' = pendingEvents,
    reservedSlots' = reservedSlots,
    revokedHandles' = revokedHandles,
    bookmarks' = bookmarks,
    nextBookmarkId' = nextBookmarkId,
    grantedFolders' = grantedFolders,
    pendingSave' = pendingSave,
    nextObjId' = nextObjId,
    totalMinted' = totalMinted,
    totalReclaimed' = totalReclaimed,
    lastOutcome' = OpOk,
    lastFsChanged' = false,
    lastHandleCountChanged' = false,
    lastListCount' = lastListCount,
    lastListFlags' = lastListFlags,
    scopedAuthorityViolation' = scopedAuthorityViolation,
    conflictPolicyViolation' = conflictPolicyViolation,
    staleHandleAccessViolation' = staleHandleAccessViolation,
    bookmarkViolation' = bookmarkViolation,
  }

  /// Owner publication / reaper cleanup (`host-handles`): retires all dropped
  /// handles from the table and frees their slots.
  action collectReleased: bool = all {
    releasedQueue.size() > 0,
    val reclaimed = releasedQueue.intersect(handles.keys())
    all {
      handles' = handles.keys().exclude(reclaimed).mapBy(k => handles.get(k)),
      releasedQueue' = Set(),
      rocOwnedHandles' = rocOwnedHandles,
      revokedHandles' = revokedHandles.union(reclaimed),
      totalReclaimed' = totalReclaimed + reclaimed.size(),
      lastOutcome' = OpOk,
      lastFsChanged' = false,
      lastHandleCountChanged' = (reclaimed.size() > 0),
      fs' = fs,
      nextHandleId' = nextHandleId,
      pendingEvents' = pendingEvents,
      reservedSlots' = reservedSlots,
      bookmarks' = bookmarks,
      nextBookmarkId' = nextBookmarkId,
      grantedFolders' = grantedFolders,
      pendingSave' = pendingSave,
      nextObjId' = nextObjId,
      totalMinted' = totalMinted,
      lastListCount' = lastListCount,
      lastListFlags' = lastListFlags,
      scopedAuthorityViolation' = scopedAuthorityViolation,
      conflictPolicyViolation' = conflictPolicyViolation,
      staleHandleAccessViolation' = staleHandleAccessViolation,
      bookmarkViolation' = bookmarkViolation,
    },
  }

  /// Host shutdown (`App` drop + `Effects::drop`): discards all queued `Event::Files`
  /// handles, reclaims all live handles, drops reservations, and clears pending save.
  action shutdownHost: bool = all {
    val allLive = handles.keys()
    all {
      handles' = Map(),
      releasedQueue' = Set(),
      pendingEvents' = List(),
      rocOwnedHandles' = Set(),
      reservedSlots' = 0,
      revokedHandles' = revokedHandles.union(allLive),
      totalReclaimed' = totalReclaimed + allLive.size(),
      pendingSave' = NoSave,
      lastOutcome' = OpCanceled,
      lastFsChanged' = false,
      lastHandleCountChanged' = (allLive.size() > 0),
      fs' = fs,
      nextHandleId' = nextHandleId,
      bookmarks' = bookmarks,
      nextBookmarkId' = nextBookmarkId,
      grantedFolders' = grantedFolders,
      nextObjId' = nextObjId,
      totalMinted' = totalMinted,
      lastListCount' = lastListCount,
      lastListFlags' = lastListFlags,
      scopedAuthorityViolation' = scopedAuthorityViolation,
      conflictPolicyViolation' = conflictPolicyViolation,
      staleHandleAccessViolation' = staleHandleAccessViolation,
      bookmarkViolation' = bookmarkViolation,
    },
  }

  // --- 4c. Scoped Folder Read & Listing Operations (`folders.rs`) ----------

  /// `Folder.files` (kind 40, `includeDirs = false`) and `Folder.children`
  /// (kind 47, `includeDirs = true`) with `limit` and exclusive `afterCursor`.
  /// Skips reparse points and atomically refuses without minting if the page
  /// exceeds `remainingHandles`.
  action folderList(h: int, includeDirs: bool, limit: int, afterCursor: int): bool = all {
    limit.in(LIST_LIMITS),
    afterCursor.in(LIST_CURSORS),
    if (not(isLiveFolderHandle(h))) {
      denyNoOp
    } else {
      val base = handles.get(h).node
      if (fs.get(base).kind != Directory) {
        denyNoOp
      } else {
        val allMatching = eligibleListChildren(base, includeDirs, afterCursor, fs)
        val clampedLimit = if (limit > MAX_LIST_LIMIT) MAX_LIST_LIMIT else limit
        val page = takePrefix(allMatching, clampedLimit)
        val truncatedBit = if (allMatching.length() > clampedLimit) 1 else 0
        val skippedBit = if (hasSkippedReparseChild(base, afterCursor, fs)) 2 else 0
        if (page.length() > remainingHandles) {
          denyNoOp
        } else {
          val count = page.length()
          val newIds = freshIdSet(nextHandleId, count)
          val scopeViol = page.indices().exists(i =>
            not(isStrictDescendant(page[i], base)) or fs.get(page[i]).kind == ReparsePoint
          )
          all {
            handles' = insertBatchHandles(handles, nextHandleId, page, base, fs),
            nextHandleId' = nextHandleId + count,
            pendingEvents' =
              if (count > 0) pendingEvents.append(newIds) else pendingEvents,
            grantedFolders' = grantedFolders.union(folderNodesIn(page, fs)),
            totalMinted' = totalMinted + count,
            lastOutcome' = OpOk,
            lastFsChanged' = false,
            lastHandleCountChanged' = (count > 0),
            lastListCount' = count,
            lastListFlags' = truncatedBit + skippedBit,
            scopedAuthorityViolation' = (scopedAuthorityViolation or scopeViol),
            fs' = fs,
            releasedQueue' = releasedQueue,
            rocOwnedHandles' = rocOwnedHandles,
            reservedSlots' = reservedSlots,
            revokedHandles' = revokedHandles,
            bookmarks' = bookmarks,
            nextBookmarkId' = nextBookmarkId,
            pendingSave' = pendingSave,
            nextObjId' = nextObjId,
            totalReclaimed' = totalReclaimed,
            conflictPolicyViolation' = conflictPolicyViolation,
            staleHandleAccessViolation' = staleHandleAccessViolation,
            bookmarkViolation' = bookmarkViolation,
          }
        }
      }
    },
  }

  /// `Folder.subdirectory` (kind 45): opens a relative descendant directory
  /// strictly inside `h`'s subtree. Rejects traversal, invalid syntax, reparse
  /// points, files, missing paths, and full handle tables.
  action folderOpenSubdirectory(h: int, rel: RelPath): bool =
    if (not(isLiveFolderHandle(h))) {
      denyNoOp
    } else {
      val base = handles.get(h).node
      match rel {
        | RelTraversal => denyNoOp
        | RelInvalidSyntax => denyNoOp
        | RelValid(target) => all {
            target.in(ALL_NODES),
            if (and {
              fs.get(base).kind == Directory,
              isStrictDescendant(target, base),
              parentsNavigable(target, base, fs),
              fs.get(target).kind == Directory,
              remainingHandles >= 1,
            }) {
              val scopeViol = not(isStrictDescendant(target, base)) or fs.get(target).kind == ReparsePoint
              mintSingleHandle(fs, FolderHandle, target, target, false, scopeViol, false, false, false)
            } else {
              denyNoOp
            },
          }
      }
    }

  /// `Folder.file` (kind 46): opens a relative descendant regular file strictly
  /// inside `h`'s subtree. Rejects traversal, invalid syntax, reparse points,
  /// directories, missing paths, and full handle tables.
  action folderOpenFile(h: int, rel: RelPath): bool =
    if (not(isLiveFolderHandle(h))) {
      denyNoOp
    } else {
      val base = handles.get(h).node
      match rel {
        | RelTraversal => denyNoOp
        | RelInvalidSyntax => denyNoOp
        | RelValid(target) => all {
            target.in(ALL_NODES),
            if (and {
              fs.get(base).kind == Directory,
              isStrictDescendant(target, base),
              parentsNavigable(target, base, fs),
              fs.get(target).kind == RegularFile,
              remainingHandles >= 1,
            }) {
              val scopeViol = not(isStrictDescendant(target, base)) or fs.get(target).kind == ReparsePoint
              mintSingleHandle(fs, FileHandle, target, base, false, scopeViol, false, false, false)
            } else {
              denyNoOp
            },
          }
      }
    }

  /// `FileTask::run` (kinds 11 / 13): reads bytes or SHA-256 digest from an open
  /// regular-file handle. Rejects stale handles and folder handles.
  action fileRead(h: int): bool =
    if (isLiveFileHandle(h)) {
      all {
        fs' = fs,
        handles' = handles,
        nextHandleId' = nextHandleId,
        releasedQueue' = releasedQueue,
        pendingEvents' = pendingEvents,
        rocOwnedHandles' = rocOwnedHandles,
        reservedSlots' = reservedSlots,
        revokedHandles' = revokedHandles,
        bookmarks' = bookmarks,
        nextBookmarkId' = nextBookmarkId,
        grantedFolders' = grantedFolders,
        pendingSave' = pendingSave,
        nextObjId' = nextObjId,
        totalMinted' = totalMinted,
        totalReclaimed' = totalReclaimed,
        lastOutcome' = OpOk,
        lastFsChanged' = false,
        lastHandleCountChanged' = false,
        lastListCount' = lastListCount,
        lastListFlags' = lastListFlags,
        scopedAuthorityViolation' = scopedAuthorityViolation,
        conflictPolicyViolation' = conflictPolicyViolation,
        staleHandleAccessViolation' = (staleHandleAccessViolation or not(isLiveHandle(h))),
        bookmarkViolation' = bookmarkViolation,
      }
    } else {
      denyNoOp
    }

  // --- 4d. Scoped Folder Write Operations (`folder_write.rs`) --------------

  /// `Folder.create_dir` (kind 53): reserves a handle slot BEFORE modifying the
  /// filesystem, creates missing intermediate/leaf directories idempotently inside
  /// `h`'s subtree, and mints a child `FolderHandle`. Refuses traversal, invalid
  /// names, reparse points, existing regular files, and full handle tables.
  action folderCreateDir(h: int, rel: RelPath): bool =
    if (not(isLiveFolderHandle(h)) or remainingHandles < 1) {
      denyNoOp
    } else {
      val base = handles.get(h).node
      match rel {
        | RelTraversal => denyNoOp
        | RelInvalidSyntax => denyNoOp
        | RelValid(target) => all {
            target.in(ALL_NODES),
            if (and {
              fs.get(base).kind == Directory,
              isStrictDescendant(target, base),
              parentsCreatable(target, base, fs),
              fs.get(target).kind == Absent or fs.get(target).kind == Directory,
            }) {
              val parent = parentOf(target)
              val fsWithParent =
                if (parent != base and fs.get(parent).kind == Absent)
                  fs.put(parent, { kind: Directory, content: 0, linkCount: 1, objectId: fs.get(parent).objectId })
                else
                  fs
              val nextFs =
                if (fsWithParent.get(target).kind == Absent)
                  fsWithParent.put(target, { kind: Directory, content: 0, linkCount: 1, objectId: fsWithParent.get(target).objectId })
                else
                  fsWithParent
              val scopeViol = not(isStrictDescendant(target, base)) or fs.get(target).kind == ReparsePoint
              mintSingleHandle(nextFs, FolderHandle, target, target, false, scopeViol, false, false, false)
            } else {
              denyNoOp
            },
          }
      }
    }

  /// `Folder.write_bytes` (kind 54): reserves a handle slot BEFORE modifying disk,
  /// enforces subtree scope, rejects reparse points/directories/multi-link targets,
  /// enforces `ConflictPolicy`, writes `payload`, and mints a `FileHandle`.
  action folderWriteBytes(h: int, rel: RelPath, payload: int, policy: ConflictPolicy): bool = all {
    payload.in(PAYLOADS),
    if (not(isLiveFolderHandle(h)) or remainingHandles < 1) {
      denyNoOp
    } else {
      val base = handles.get(h).node
      match rel {
        | RelTraversal => denyNoOp
        | RelInvalidSyntax => denyNoOp
        | RelValid(target) => all {
            target.in(ALL_NODES),
            val targetState = fs.get(target)
            val allowedByPolicy = match policy {
              | FailIfExists => targetState.kind == Absent
              | Overwrite =>
                  targetState.kind == Absent
                    or (targetState.kind == RegularFile and targetState.linkCount == 1)
            }
            if (and {
              fs.get(base).kind == Directory,
              isStrictDescendant(target, base),
              parentsNavigable(target, base, fs),
              allowedByPolicy,
            }) {
              val nextFs = fs.put(target, {
                kind: RegularFile,
                content: payload,
                linkCount: 1,
                objectId: targetState.objectId,
              })
              val scopeViol = not(isStrictDescendant(target, base)) or targetState.kind == ReparsePoint
              val conflictViol = (policy == FailIfExists) and (targetState.kind == RegularFile)
              mintSingleHandle(nextFs, FileHandle, target, base, false, scopeViol, conflictViol, false, false)
            } else {
              denyNoOp
            },
          }
      }
    },
  }

  /// `Folder.write_file` (kind 55): copies content from an open `FileHandle`
  /// `srcH` into `rel` inside `folderH`'s subtree. Reserves a handle slot first
  /// and enforces `ConflictPolicy`, `single_link`, and non-reparse guards.
  action folderWriteFile(
    folderH: int,
    srcH: int,
    rel: RelPath,
    policy: ConflictPolicy
  ): bool =
    if (not(isLiveFolderHandle(folderH)) or not(isLiveFileHandle(srcH)) or remainingHandles < 1) {
      denyNoOp
    } else {
      val base = handles.get(folderH).node
      val srcNode = handles.get(srcH).node
      val srcContent = fs.get(srcNode).content
      match rel {
        | RelTraversal => denyNoOp
        | RelInvalidSyntax => denyNoOp
        | RelValid(target) => all {
            target.in(ALL_NODES),
            val targetState = fs.get(target)
            val allowedByPolicy = match policy {
              | FailIfExists => targetState.kind == Absent
              | Overwrite =>
                  targetState.kind == Absent
                    or (targetState.kind == RegularFile and targetState.linkCount == 1)
            }
            if (and {
              fs.get(base).kind == Directory,
              isStrictDescendant(target, base),
              parentsNavigable(target, base, fs),
              allowedByPolicy,
            }) {
              val nextFs = fs.put(target, {
                kind: RegularFile,
                content: srcContent,
                linkCount: 1,
                objectId: targetState.objectId,
              })
              val scopeViol = not(isStrictDescendant(target, base)) or targetState.kind == ReparsePoint
              val conflictViol = (policy == FailIfExists) and (targetState.kind == RegularFile)
              mintSingleHandle(nextFs, FileHandle, target, base, false, scopeViol, conflictViol, false, false)
            } else {
              denyNoOp
            },
          }
      }
    }

  /// `Folder.copy_file` (kind 56): copies a regular file from `fromRel` to `toRel`
  /// strictly inside `h`'s subtree. Reserves a handle slot first and enforces
  /// `ConflictPolicy` and `single_link` on replacement.
  action folderCopyFile(
    h: int,
    fromRel: RelPath,
    toRel: RelPath,
    policy: ConflictPolicy
  ): bool =
    if (not(isLiveFolderHandle(h)) or remainingHandles < 1) {
      denyNoOp
    } else {
      val base = handles.get(h).node
      match fromRel {
        | RelTraversal => denyNoOp
        | RelInvalidSyntax => denyNoOp
        | RelValid(src) => match toRel {
            | RelTraversal => denyNoOp
            | RelInvalidSyntax => denyNoOp
            | RelValid(dst) => all {
                src.in(ALL_NODES),
                dst.in(ALL_NODES),
                val srcState = fs.get(src)
                val dstState = fs.get(dst)
                val allowedByPolicy = match policy {
                  | FailIfExists => dstState.kind == Absent
                  | Overwrite =>
                      dstState.kind == Absent
                        or (dstState.kind == RegularFile and dstState.linkCount == 1)
                }
                if (and {
                  fs.get(base).kind == Directory,
                  isStrictDescendant(src, base),
                  parentsNavigable(src, base, fs),
                  srcState.kind == RegularFile,
                  isStrictDescendant(dst, base),
                  parentsNavigable(dst, base, fs),
                  allowedByPolicy,
                }) {
                  val nextFs = fs.put(dst, {
                    kind: RegularFile,
                    content: srcState.content,
                    linkCount: 1,
                    objectId: dstState.objectId,
                  })
                  val scopeViol = not(isStrictDescendant(src, base))
                    or not(isStrictDescendant(dst, base))
                    or srcState.kind == ReparsePoint
                    or dstState.kind == ReparsePoint
                  val conflictViol = (policy == FailIfExists) and (dstState.kind == RegularFile)
                  mintSingleHandle(nextFs, FileHandle, dst, base, false, scopeViol, conflictViol, false, false)
                } else {
                  denyNoOp
                },
              }
          }
      }
    }

  /// `Folder.rename_file` (kind 57): moves a single-link regular file from
  /// `fromRel` to `toRel` strictly inside `h`'s subtree. Reserves a handle slot
  /// first, enforces `single_link` on source and any distinct existing target,
  /// enforces `ConflictPolicy`, and mints a snapshot `FileHandle`.
  action folderRenameFile(
    h: int,
    fromRel: RelPath,
    toRel: RelPath,
    policy: ConflictPolicy
  ): bool =
    if (not(isLiveFolderHandle(h)) or remainingHandles < 1) {
      denyNoOp
    } else {
      val base = handles.get(h).node
      match fromRel {
        | RelTraversal => denyNoOp
        | RelInvalidSyntax => denyNoOp
        | RelValid(src) => match toRel {
            | RelTraversal => denyNoOp
            | RelInvalidSyntax => denyNoOp
            | RelValid(dst) => all {
                src.in(ALL_NODES),
                dst.in(ALL_NODES),
                val srcState = fs.get(src)
                val dstState = fs.get(dst)
                val sameFile = (src == dst)
                val allowedByPolicy = match policy {
                  | FailIfExists => dstState.kind == Absent
                  | Overwrite =>
                      dstState.kind == Absent
                        or sameFile
                        or (dstState.kind == RegularFile and dstState.linkCount == 1)
                }
                if (and {
                  fs.get(base).kind == Directory,
                  isStrictDescendant(src, base),
                  parentsNavigable(src, base, fs),
                  srcState.kind == RegularFile,
                  srcState.linkCount == 1,
                  isStrictDescendant(dst, base),
                  parentsNavigable(dst, base, fs),
                  allowedByPolicy,
                }) {
                  val nextFs =
                    if (sameFile)
                      fs
                    else
                      fs
                        .put(dst, {
                          kind: RegularFile,
                          content: srcState.content,
                          linkCount: 1,
                          objectId: srcState.objectId,
                        })
                        .put(src, {
                          kind: Absent,
                          content: 0,
                          linkCount: 0,
                          objectId: srcState.objectId,
                        })
                  val scopeViol = not(isStrictDescendant(src, base))
                    or not(isStrictDescendant(dst, base))
                    or srcState.kind == ReparsePoint
                    or dstState.kind == ReparsePoint
                  val conflictViol = (policy == FailIfExists) and (dstState.kind == RegularFile)
                  mintSingleHandle(nextFs, FileHandle, dst, base, false, scopeViol, conflictViol, false, false)
                } else {
                  denyNoOp
                },
              }
          }
      }
    }

  /// `Folder.delete_file` (kind 58): removes a single-link regular file inside
  /// `h`'s subtree. Mints no handle, so it succeeds even when the handle table
  /// is at `MAX_HANDLES`. Rejects traversal, reparse points, directories, and
  /// multi-link files.
  action folderDeleteFile(h: int, rel: RelPath): bool =
    if (not(isLiveFolderHandle(h))) {
      denyNoOp
    } else {
      val base = handles.get(h).node
      match rel {
        | RelTraversal => denyNoOp
        | RelInvalidSyntax => denyNoOp
        | RelValid(target) => all {
            target.in(ALL_NODES),
            val targetState = fs.get(target)
            if (and {
              fs.get(base).kind == Directory,
              isStrictDescendant(target, base),
              parentsNavigable(target, base, fs),
              targetState.kind == RegularFile,
              targetState.linkCount == 1,
            }) {
              val nextFs = fs.put(target, {
                kind: Absent,
                content: 0,
                linkCount: 0,
                objectId: targetState.objectId,
              })
              val scopeViol = not(isStrictDescendant(target, base)) or targetState.kind == ReparsePoint
              all {
                fs' = nextFs,
                handles' = handles,
                nextHandleId' = nextHandleId,
                releasedQueue' = releasedQueue,
                pendingEvents' = pendingEvents,
                rocOwnedHandles' = rocOwnedHandles,
                reservedSlots' = reservedSlots,
                revokedHandles' = revokedHandles,
                bookmarks' = bookmarks,
                nextBookmarkId' = nextBookmarkId,
                grantedFolders' = grantedFolders,
                pendingSave' = pendingSave,
                nextObjId' = nextObjId,
                totalMinted' = totalMinted,
                totalReclaimed' = totalReclaimed,
                lastOutcome' = OpOk,
                lastFsChanged' = (nextFs != fs),
                lastHandleCountChanged' = false,
                lastListCount' = lastListCount,
                lastListFlags' = lastListFlags,
                scopedAuthorityViolation' = (scopedAuthorityViolation or scopeViol),
                conflictPolicyViolation' = conflictPolicyViolation,
                staleHandleAccessViolation' = staleHandleAccessViolation,
                bookmarkViolation' = bookmarkViolation,
              }
            } else {
              denyNoOp
            },
          }
      }
    }

  // --- 4e. Save As Exclusive Create / Overwrite & TOCTOU (`pickers.rs`) ----

  /// Phase 1 of Save As (`pickers::bound_save` -> `Destination::bind`):
  /// binds an existing single-link regular file (requiring explicit user
  /// overwrite confirmation) or an absent destination (without creating it yet).
  /// Refuses stale/non-file sources, reparse points, directories, hard links,
  /// and unconfirmed overwrites.
  action saveAsBind(srcH: int, targetNode: int, confirmOverwrite: bool): bool = all {
    targetNode.in(ALL_NODES),
    pendingSave == NoSave,
    val parent = parentOf(targetNode)
    if (not(isLiveFileHandle(srcH)) or parent == NO_NODE or fs.get(parent).kind != Directory) {
      denyNoOp
    } else {
      val srcContent = fs.get(handles.get(srcH).node).content
      val parentObjId = fs.get(parent).objectId
      val targetState = fs.get(targetNode)
      if (targetState.kind == Absent) {
        all {
          pendingSave' = SaveNew({
            targetNode: targetNode,
            parentNode: parent,
            parentObjId: parentObjId,
            srcContent: srcContent,
          }),
          lastOutcome' = OpOk,
          lastFsChanged' = false,
          lastHandleCountChanged' = false,
          fs' = fs,
          handles' = handles,
          nextHandleId' = nextHandleId,
          releasedQueue' = releasedQueue,
          pendingEvents' = pendingEvents,
          rocOwnedHandles' = rocOwnedHandles,
          reservedSlots' = reservedSlots,
          revokedHandles' = revokedHandles,
          bookmarks' = bookmarks,
          nextBookmarkId' = nextBookmarkId,
          grantedFolders' = grantedFolders,
          nextObjId' = nextObjId,
          totalMinted' = totalMinted,
          totalReclaimed' = totalReclaimed,
          lastListCount' = lastListCount,
          lastListFlags' = lastListFlags,
          scopedAuthorityViolation' = scopedAuthorityViolation,
          conflictPolicyViolation' = conflictPolicyViolation,
          staleHandleAccessViolation' = staleHandleAccessViolation,
          bookmarkViolation' = bookmarkViolation,
        }
      } else if (targetState.kind == RegularFile and targetState.linkCount == 1) {
        if (confirmOverwrite) {
          all {
            pendingSave' = SaveExisting({
              targetNode: targetNode,
              parentNode: parent,
              parentObjId: parentObjId,
              srcContent: srcContent,
            }),
            lastOutcome' = OpOk,
            lastFsChanged' = false,
            lastHandleCountChanged' = false,
            fs' = fs,
            handles' = handles,
            nextHandleId' = nextHandleId,
            releasedQueue' = releasedQueue,
            pendingEvents' = pendingEvents,
            rocOwnedHandles' = rocOwnedHandles,
            reservedSlots' = reservedSlots,
            revokedHandles' = revokedHandles,
            bookmarks' = bookmarks,
            nextBookmarkId' = nextBookmarkId,
            grantedFolders' = grantedFolders,
            nextObjId' = nextObjId,
            totalMinted' = totalMinted,
            totalReclaimed' = totalReclaimed,
            lastListCount' = lastListCount,
            lastListFlags' = lastListFlags,
            scopedAuthorityViolation' = scopedAuthorityViolation,
            conflictPolicyViolation' = conflictPolicyViolation,
            staleHandleAccessViolation' = staleHandleAccessViolation,
            bookmarkViolation' = bookmarkViolation,
          }
        } else {
          // User declined overwrite confirmation: no destination bound, FS untouched.
          denyNoOp
        }
      } else {
        // Reparse point, directory, or hard-linked file refused.
        denyNoOp
      }
    },
  }

  /// Phase 2 of Save As (`Destination::open` + `files::write_range`):
  /// verifies parent directory identity has not changed, uses exclusive
  /// `FILE_CREATE` for `SaveNew` (refusing late arrivals or symlinks), and
  /// re-verifies `single_link` for `SaveExisting`.
  action saveAsCommit: bool = all {
    pendingSave != NoSave,
    match pendingSave {
      | NoSave => all { false, denyNoOp }
      | SaveNew(info) => {
          val parentUnchanged =
            fs.get(info.parentNode).kind == Directory
              and fs.get(info.parentNode).objectId == info.parentObjId
          val targetState = fs.get(info.targetNode)
          if (parentUnchanged and targetState.kind == Absent) {
            val nextFs = fs.put(info.targetNode, {
              kind: RegularFile,
              content: info.srcContent,
              linkCount: 1,
              objectId: targetState.objectId,
            })
            all {
              fs' = nextFs,
              pendingSave' = NoSave,
              lastOutcome' = OpOk,
              lastFsChanged' = (nextFs != fs),
              lastHandleCountChanged' = false,
              handles' = handles,
              nextHandleId' = nextHandleId,
              releasedQueue' = releasedQueue,
              pendingEvents' = pendingEvents,
              rocOwnedHandles' = rocOwnedHandles,
              reservedSlots' = reservedSlots,
              revokedHandles' = revokedHandles,
              bookmarks' = bookmarks,
              nextBookmarkId' = nextBookmarkId,
              grantedFolders' = grantedFolders,
              nextObjId' = nextObjId,
              totalMinted' = totalMinted,
              totalReclaimed' = totalReclaimed,
              lastListCount' = lastListCount,
              lastListFlags' = lastListFlags,
              scopedAuthorityViolation' = scopedAuthorityViolation,
              conflictPolicyViolation' = (conflictPolicyViolation or (targetState.kind == RegularFile)),
              staleHandleAccessViolation' = staleHandleAccessViolation,
              bookmarkViolation' = bookmarkViolation,
            }
          } else {
            // Parent replaced or late arrival / reparse appeared at destination.
            all {
              pendingSave' = NoSave,
              lastOutcome' = OpDenied,
              lastFsChanged' = false,
              lastHandleCountChanged' = false,
              fs' = fs,
              handles' = handles,
              nextHandleId' = nextHandleId,
              releasedQueue' = releasedQueue,
              pendingEvents' = pendingEvents,
              rocOwnedHandles' = rocOwnedHandles,
              reservedSlots' = reservedSlots,
              revokedHandles' = revokedHandles,
              bookmarks' = bookmarks,
              nextBookmarkId' = nextBookmarkId,
              grantedFolders' = grantedFolders,
              nextObjId' = nextObjId,
              totalMinted' = totalMinted,
              totalReclaimed' = totalReclaimed,
              lastListCount' = lastListCount,
              lastListFlags' = lastListFlags,
              scopedAuthorityViolation' = scopedAuthorityViolation,
              conflictPolicyViolation' = conflictPolicyViolation,
              staleHandleAccessViolation' = staleHandleAccessViolation,
              bookmarkViolation' = bookmarkViolation,
            }
          }
        }
      | SaveExisting(info) => {
          val parentUnchanged =
            fs.get(info.parentNode).kind == Directory
              and fs.get(info.parentNode).objectId == info.parentObjId
          val targetState = fs.get(info.targetNode)
          if (parentUnchanged and targetState.kind == RegularFile and targetState.linkCount == 1) {
            val nextFs = fs.put(info.targetNode, {
              kind: RegularFile,
              content: info.srcContent,
              linkCount: 1,
              objectId: targetState.objectId,
            })
            all {
              fs' = nextFs,
              pendingSave' = NoSave,
              lastOutcome' = OpOk,
              lastFsChanged' = (nextFs != fs),
              lastHandleCountChanged' = false,
              handles' = handles,
              nextHandleId' = nextHandleId,
              releasedQueue' = releasedQueue,
              pendingEvents' = pendingEvents,
              rocOwnedHandles' = rocOwnedHandles,
              reservedSlots' = reservedSlots,
              revokedHandles' = revokedHandles,
              bookmarks' = bookmarks,
              nextBookmarkId' = nextBookmarkId,
              grantedFolders' = grantedFolders,
              nextObjId' = nextObjId,
              totalMinted' = totalMinted,
              totalReclaimed' = totalReclaimed,
              lastListCount' = lastListCount,
              lastListFlags' = lastListFlags,
              scopedAuthorityViolation' = scopedAuthorityViolation,
              conflictPolicyViolation' = conflictPolicyViolation,
              staleHandleAccessViolation' = staleHandleAccessViolation,
              bookmarkViolation' = bookmarkViolation,
            }
          } else {
            // Parent replaced or target acquired an extra hard link / changed kind.
            all {
              pendingSave' = NoSave,
              lastOutcome' = OpDenied,
              lastFsChanged' = false,
              lastHandleCountChanged' = false,
              fs' = fs,
              handles' = handles,
              nextHandleId' = nextHandleId,
              releasedQueue' = releasedQueue,
              pendingEvents' = pendingEvents,
              rocOwnedHandles' = rocOwnedHandles,
              reservedSlots' = reservedSlots,
              revokedHandles' = revokedHandles,
              bookmarks' = bookmarks,
              nextBookmarkId' = nextBookmarkId,
              grantedFolders' = grantedFolders,
              nextObjId' = nextObjId,
              totalMinted' = totalMinted,
              totalReclaimed' = totalReclaimed,
              lastListCount' = lastListCount,
              lastListFlags' = lastListFlags,
              scopedAuthorityViolation' = scopedAuthorityViolation,
              conflictPolicyViolation' = conflictPolicyViolation,
              staleHandleAccessViolation' = staleHandleAccessViolation,
              bookmarkViolation' = bookmarkViolation,
            }
          }
        }
    },
  }

  /// Cancel or drop an uncommitted Save As destination without modifying disk.
  action saveAsCancel: bool = all {
    pendingSave != NoSave,
    pendingSave' = NoSave,
    lastOutcome' = OpCanceled,
    lastFsChanged' = false,
    lastHandleCountChanged' = false,
    fs' = fs,
    handles' = handles,
    nextHandleId' = nextHandleId,
    releasedQueue' = releasedQueue,
    pendingEvents' = pendingEvents,
    rocOwnedHandles' = rocOwnedHandles,
    reservedSlots' = reservedSlots,
    revokedHandles' = revokedHandles,
    bookmarks' = bookmarks,
    nextBookmarkId' = nextBookmarkId,
    grantedFolders' = grantedFolders,
    nextObjId' = nextObjId,
    totalMinted' = totalMinted,
    totalReclaimed' = totalReclaimed,
    lastListCount' = lastListCount,
    lastListFlags' = lastListFlags,
    scopedAuthorityViolation' = scopedAuthorityViolation,
    conflictPolicyViolation' = conflictPolicyViolation,
    staleHandleAccessViolation' = staleHandleAccessViolation,
    bookmarkViolation' = bookmarkViolation,
  }

  // --- 4f. Persisted Folder Bookmarks (`bookmarks.rs` + `effects.rs`) ------

  /// `Folder.bookmark` (kind 49): persists a deduplicated bookmark token for a
  /// live `FolderHandle`. Refuses stale handles and `FileHandle`s.
  action folderBookmark(h: int): bool =
    if (not(isLiveFolderHandle(h))) {
      denyNoOp
    } else {
      val targetNode = handles.get(h).node
      val alreadyExists = hasBookmarkForNode(bookmarks, targetNode)
      all {
        bookmarks' =
          if (alreadyExists) bookmarks
          else bookmarks.put(nextBookmarkId, targetNode),
        nextBookmarkId' =
          if (alreadyExists) nextBookmarkId
          else nextBookmarkId + 1,
        lastOutcome' = OpOk,
        lastFsChanged' = false,
        lastHandleCountChanged' = false,
        fs' = fs,
        handles' = handles,
        nextHandleId' = nextHandleId,
        releasedQueue' = releasedQueue,
        pendingEvents' = pendingEvents,
        rocOwnedHandles' = rocOwnedHandles,
        reservedSlots' = reservedSlots,
        revokedHandles' = revokedHandles,
        grantedFolders' = grantedFolders,
        pendingSave' = pendingSave,
        nextObjId' = nextObjId,
        totalMinted' = totalMinted,
        totalReclaimed' = totalReclaimed,
        lastListCount' = lastListCount,
        lastListFlags' = lastListFlags,
        scopedAuthorityViolation' = scopedAuthorityViolation,
        conflictPolicyViolation' = conflictPolicyViolation,
        staleHandleAccessViolation' = staleHandleAccessViolation,
        bookmarkViolation' = (bookmarkViolation or not(targetNode.in(grantedFolders))),
      }
    }

  /// `Files.open_bookmark` (kind 50): looks up `bmId` in `bookmarks` and reopens
  /// the previously granted folder via `Entry::for_folder`. Refuses unknown tokens,
  /// deleted/non-directory targets, reparse points, and full handle tables.
  action openBookmark(bmId: int): bool =
    if (not(bmId.in(bookmarks.keys()))) {
      denyNoOp
    } else {
      val targetNode = bookmarks.get(bmId)
      if (fs.get(targetNode).kind == Directory and remainingHandles >= 1) {
        val bmViol = not(targetNode.in(grantedFolders)) or fs.get(targetNode).kind != Directory
        mintSingleHandle(fs, FolderHandle, targetNode, targetNode, true, false, false, false, bmViol)
      } else {
        denyNoOp
      }
    }

  // --- 4g. External Filesystem / TOCTOU Environment ------------------------

  /// External process creates a file at an absent slot (e.g., racing `SaveNew`).
  action envLateArrival(node: int, payload: int): bool = all {
    node.in(Set(FILE_A2, SUB_FILE2)),
    payload.in(PAYLOADS),
    fs.get(node).kind == Absent,
    fs.get(parentOf(node)).kind == Directory,
    fs' = fs.put(node, {
      kind: RegularFile,
      content: payload,
      linkCount: 1,
      objectId: fs.get(node).objectId,
    }),
    lastOutcome' = OpEnv,
    lastFsChanged' = true,
    lastHandleCountChanged' = false,
    handles' = handles,
    nextHandleId' = nextHandleId,
    releasedQueue' = releasedQueue,
    pendingEvents' = pendingEvents,
    rocOwnedHandles' = rocOwnedHandles,
    reservedSlots' = reservedSlots,
    revokedHandles' = revokedHandles,
    bookmarks' = bookmarks,
    nextBookmarkId' = nextBookmarkId,
    grantedFolders' = grantedFolders,
    pendingSave' = pendingSave,
    nextObjId' = nextObjId,
    totalMinted' = totalMinted,
    totalReclaimed' = totalReclaimed,
    lastListCount' = lastListCount,
    lastListFlags' = lastListFlags,
    scopedAuthorityViolation' = scopedAuthorityViolation,
    conflictPolicyViolation' = conflictPolicyViolation,
    staleHandleAccessViolation' = staleHandleAccessViolation,
    bookmarkViolation' = bookmarkViolation,
  }

  /// External process adds a hard link to a regular file (`linkCount` 1 -> 2).
  action envAddHardLink(node: int): bool = all {
    node.in(Set(FILE_A2, SUB_FILE2)),
    fs.get(node).kind == RegularFile,
    fs.get(node).linkCount == 1,
    fs' = fs.put(node, { ...fs.get(node), linkCount: 2 }),
    lastOutcome' = OpEnv,
    lastFsChanged' = true,
    lastHandleCountChanged' = false,
    handles' = handles,
    nextHandleId' = nextHandleId,
    releasedQueue' = releasedQueue,
    pendingEvents' = pendingEvents,
    rocOwnedHandles' = rocOwnedHandles,
    reservedSlots' = reservedSlots,
    revokedHandles' = revokedHandles,
    bookmarks' = bookmarks,
    nextBookmarkId' = nextBookmarkId,
    grantedFolders' = grantedFolders,
    pendingSave' = pendingSave,
    nextObjId' = nextObjId,
    totalMinted' = totalMinted,
    totalReclaimed' = totalReclaimed,
    lastListCount' = lastListCount,
    lastListFlags' = lastListFlags,
    scopedAuthorityViolation' = scopedAuthorityViolation,
    conflictPolicyViolation' = conflictPolicyViolation,
    staleHandleAccessViolation' = staleHandleAccessViolation,
    bookmarkViolation' = bookmarkViolation,
  }

  /// External process replaces a directory with a new object identity (rename + recreate).
  action envReplaceDir(dirNode: int): bool = all {
    dirNode.in(Set(SUB_DIR, NEW_DIR)),
    fs.get(dirNode).kind == Directory,
    fs' = fs.put(dirNode, { ...fs.get(dirNode), objectId: nextObjId }),
    nextObjId' = nextObjId + 1,
    lastOutcome' = OpEnv,
    lastFsChanged' = true,
    lastHandleCountChanged' = false,
    handles' = handles,
    nextHandleId' = nextHandleId,
    releasedQueue' = releasedQueue,
    pendingEvents' = pendingEvents,
    rocOwnedHandles' = rocOwnedHandles,
    reservedSlots' = reservedSlots,
    revokedHandles' = revokedHandles,
    bookmarks' = bookmarks,
    nextBookmarkId' = nextBookmarkId,
    grantedFolders' = grantedFolders,
    pendingSave' = pendingSave,
    totalMinted' = totalMinted,
    totalReclaimed' = totalReclaimed,
    lastListCount' = lastListCount,
    lastListFlags' = lastListFlags,
    scopedAuthorityViolation' = scopedAuthorityViolation,
    conflictPolicyViolation' = conflictPolicyViolation,
    staleHandleAccessViolation' = staleHandleAccessViolation,
    bookmarkViolation' = bookmarkViolation,
  }

  /// External process replaces `NEW_DIR` with a reparse point (e.g., racing `open_bookmark`).
  action envSwapNewDirToReparse: bool = all {
    fs.get(NEW_DIR).kind == Directory,
    fs' = fs.put(NEW_DIR, {
      kind: ReparsePoint,
      content: 0,
      linkCount: 1,
      objectId: nextObjId,
    }),
    nextObjId' = nextObjId + 1,
    lastOutcome' = OpEnv,
    lastFsChanged' = true,
    lastHandleCountChanged' = false,
    handles' = handles,
    nextHandleId' = nextHandleId,
    releasedQueue' = releasedQueue,
    pendingEvents' = pendingEvents,
    rocOwnedHandles' = rocOwnedHandles,
    reservedSlots' = reservedSlots,
    revokedHandles' = revokedHandles,
    bookmarks' = bookmarks,
    nextBookmarkId' = nextBookmarkId,
    grantedFolders' = grantedFolders,
    pendingSave' = pendingSave,
    totalMinted' = totalMinted,
    totalReclaimed' = totalReclaimed,
    lastListCount' = lastListCount,
    lastListFlags' = lastListFlags,
    scopedAuthorityViolation' = scopedAuthorityViolation,
    conflictPolicyViolation' = conflictPolicyViolation,
    staleHandleAccessViolation' = staleHandleAccessViolation,
    bookmarkViolation' = bookmarkViolation,
  }

  // --- Subsystem Step Groupings --------------------------------------------

  action pickerAndDirectStep: bool = any {
    { nondet n = Set(FILE_A1, FILE_A2, SUB_FILE1, REPARSE_FILE, ROOT_A).oneOf(); pickerOpenFile(n) },
    { nondet n = Set(ROOT_A, SUB_DIR, NEW_DIR, REPARSE_DIR, FILE_A1).oneOf(); pickerOpenFolder(n) },
    { nondet p = DIRECT_PATH_INPUTS.oneOf(); directOpenFolder(p) },
    { nondet p = DIRECT_PATH_INPUTS.oneOf(); directOpenFile(p) },
  }

  action lifecycleStep: bool = any {
    deliverPendingEvent,
    dropPendingEvent,
    reserveWriteSlot,
    releaseWriteSlot,
    { nondet h = handles.keys().oneOf(); rocReleaseBox(h) },
    collectReleased,
    shutdownHost,
  }

  action folderReadStep: bool = any {
    {
      nondet h = handles.keys().union(PROBE_HANDLES).oneOf()
      nondet incDirs = Set(false, true).oneOf()
      nondet lim = LIST_LIMITS.oneOf()
      nondet cur = LIST_CURSORS.oneOf()
      folderList(h, incDirs, lim, cur)
    },
    {
      nondet h = handles.keys().union(PROBE_HANDLES).oneOf()
      nondet rel = REL_PATH_INPUTS.oneOf()
      folderOpenSubdirectory(h, rel)
    },
    {
      nondet h = handles.keys().union(PROBE_HANDLES).oneOf()
      nondet rel = REL_PATH_INPUTS.oneOf()
      folderOpenFile(h, rel)
    },
    {
      nondet h = handles.keys().union(PROBE_HANDLES).oneOf()
      fileRead(h)
    },
  }

  action folderWriteStep: bool = any {
    {
      nondet h = handles.keys().union(PROBE_HANDLES).oneOf()
      nondet rel = REL_PATH_INPUTS.oneOf()
      folderCreateDir(h, rel)
    },
    {
      nondet h = handles.keys().union(PROBE_HANDLES).oneOf()
      nondet rel = REL_PATH_INPUTS.oneOf()
      nondet payload = PAYLOADS.oneOf()
      nondet pol = Set(Overwrite, FailIfExists).oneOf()
      folderWriteBytes(h, rel, payload, pol)
    },
    {
      nondet fh = handles.keys().union(PROBE_HANDLES).oneOf()
      nondet sh = handles.keys().union(PROBE_HANDLES).oneOf()
      nondet rel = REL_PATH_INPUTS.oneOf()
      nondet pol = Set(Overwrite, FailIfExists).oneOf()
      folderWriteFile(fh, sh, rel, pol)
    },
    {
      nondet h = handles.keys().union(PROBE_HANDLES).oneOf()
      nondet src = REL_PATH_INPUTS.oneOf()
      nondet dst = REL_PATH_INPUTS.oneOf()
      nondet pol = Set(Overwrite, FailIfExists).oneOf()
      folderCopyFile(h, src, dst, pol)
    },
    {
      nondet h = handles.keys().union(PROBE_HANDLES).oneOf()
      nondet src = REL_PATH_INPUTS.oneOf()
      nondet dst = REL_PATH_INPUTS.oneOf()
      nondet pol = Set(Overwrite, FailIfExists).oneOf()
      folderRenameFile(h, src, dst, pol)
    },
    {
      nondet h = handles.keys().union(PROBE_HANDLES).oneOf()
      nondet rel = REL_PATH_INPUTS.oneOf()
      folderDeleteFile(h, rel)
    },
  }

  action saveAsStep: bool = any {
    {
      nondet sh = handles.keys().union(PROBE_HANDLES).oneOf()
      nondet dst = Set(FILE_A1, FILE_A2, SUB_FILE1, SUB_FILE2, REPARSE_FILE, HARDLINK_FILE, SUB_DIR).oneOf()
      nondet confirm = Set(false, true).oneOf()
      saveAsBind(sh, dst, confirm)
    },
    saveAsCommit,
    saveAsCancel,
  }

  action bookmarkStep: bool = any {
    {
      nondet h = handles.keys().union(PROBE_HANDLES).oneOf()
      folderBookmark(h)
    },
    {
      nondet bm = bookmarks.keys().union(PROBE_BOOKMARKS).oneOf()
      openBookmark(bm)
    },
  }

  action envStep: bool = any {
    {
      nondet n = Set(FILE_A2, SUB_FILE2).oneOf()
      nondet p = PAYLOADS.oneOf()
      envLateArrival(n, p)
    },
    {
      nondet n = Set(FILE_A2, SUB_FILE2).oneOf()
      envAddHardLink(n)
    },
    {
      nondet d = Set(SUB_DIR, NEW_DIR).oneOf()
      envReplaceDir(d)
    },
    envSwapNewDirToReparse,
  }

  /// Top-level nondeterministic step relation grouped evenly across subsystems.
  action step: bool = any {
    pickerAndDirectStep,
    lifecycleStep,
    folderReadStep,
    folderWriteStep,
    saveAsStep,
    bookmarkStep,
    envStep,
  }

  // =========================================================================
  // 5. Safety Invariants
  // =========================================================================

  /// Domain bounds and structural well-formedness.
  val invTypeOk: bool = and {
    fs.keys() == ALL_NODES,
    nextHandleId >= 1,
    nextBookmarkId >= 1,
    nextObjId >= 200,
    reservedSlots >= 0,
    totalMinted >= 0,
    totalReclaimed >= 0,
    releasedQueue.subseteq(handles.keys()),
    rocOwnedHandles.subseteq(handles.keys()),
    rocOwnedHandles.intersect(releasedQueue) == Set(),
    handles.keys().forall(h => and {
      h >= 1,
      h < nextHandleId,
      handles.get(h).node.in(ALL_NODES),
      handles.get(h).grantedRoot.in(ALL_NODES),
    }),
    bookmarks.keys().forall(bm => and {
      bm >= 1,
      bm < nextBookmarkId,
      bookmarks.get(bm).in(ALL_NODES),
    }),
    grantedFolders.subseteq(ALL_NODES),
  }

  /// Handle-table ceiling and exact leak-free ownership accounting:
  /// live + reserved slots never exceed `MAX_HANDLES`, every minted handle is
  /// either currently live or reclaimed, and every live handle in the table
  /// is owned by Roc, queued in an undelivered `Event::Files`, or awaiting
  /// `collect_released` (no orphaned/leaked handles).
  val invHandleCeilingRespected: bool = and {
    handles.keys().size() + reservedSlots <= MAX_HANDLES,
    totalMinted - totalReclaimed == handles.keys().size(),
    handles.keys() == rocOwnedHandles.union(allPendingEventHandles(pendingEvents)).union(releasedQueue),
  }

  /// Scoped authority: no capability handle ever points to a reparse point or to
  /// the ungranted sibling tree (`ROOT_B` / `OUTSIDE_FILE`), `OUTSIDE_FILE` is
  /// never modified by operations scoped to `ROOT_A`, and every handle stays
  /// within its granted subtree.
  val invScopedAuthority: bool = and {
    not(scopedAuthorityViolation),
    fs.get(OUTSIDE_FILE).kind == RegularFile,
    fs.get(OUTSIDE_FILE).content == 99,
    fs.get(HARDLINK_FILE).kind == RegularFile,
    fs.get(HARDLINK_FILE).content == 7,
    fs.get(REPARSE_DIR).kind == ReparsePoint,
    fs.get(REPARSE_FILE).kind == ReparsePoint,
    handles.keys().forall(h => {
      val e = handles.get(h)
      and {
        e.node != REPARSE_DIR,
        e.node != REPARSE_FILE,
        e.node != ROOT_B,
        e.node != OUTSIDE_FILE,
        isWithinSubtree(e.node, e.grantedRoot),
      }
    }),
  }

  /// `FailIfExists` conflict policy is never violated.
  val invConflictPolicyRespected: bool =
    not(conflictPolicyViolation)

  /// Refused/denied operations never mutate filesystem state or leak handles.
  val invDenialLeavesTargetUntouched: bool =
    (lastOutcome == OpDenied) implies (not(lastFsChanged) and not(lastHandleCountChanged))

  /// Stale, revoked, or unallocated handle IDs never authorize access and are
  /// strictly disjoint from the live handle table.
  val invNoStaleHandleAccess: bool = and {
    not(staleHandleAccessViolation),
    handles.keys().intersect(revokedHandles) == Set(),
  }

  /// Bookmarks only reference previously granted folders, never ungranted roots,
  /// regular files, or reparse points, and reopened bookmark handles never bind
  /// a reparse point or non-directory.
  val invBookmarkAuthorityBounded: bool = and {
    not(bookmarkViolation),
    bookmarks.keys().forall(bm => {
      val target = bookmarks.get(bm)
      and {
        target.in(grantedFolders),
        target != ROOT_B,
        target != OUTSIDE_FILE,
        target != REPARSE_DIR,
        target != REPARSE_FILE,
      }
    }),
    handles.keys().forall(h => {
      val e = handles.get(h)
      e.fromBookmark implies and {
        e.kind == FolderHandle,
        e.node.in(grantedFolders),
        e.node != REPARSE_DIR,
        e.node != REPARSE_FILE,
      }
    }),
  }

  /// Top-level conjunction of all safety invariants.
  val allInvariants: bool = and {
    invTypeOk,
    invHandleCeilingRespected,
    invScopedAuthority,
    invConflictPolicyRespected,
    invDenialLeavesTargetUntouched,
    invNoStaleHandleAccess,
    invBookmarkAuthorityBounded,
  }

  // =========================================================================
  // 6. Witness & Reachability `run` Tests (`quint test models/file_capabilities.qnt`)
  // =========================================================================

  /// Scoped traversal, write, copy, rename, and cursor-paginated listing inside
  /// a granted folder subtree.
  run scopedTraversalAndWriteTest =
    init
      .then(pickerOpenFolder(ROOT_A))
      .then(deliverPendingEvent)
      .expect(handles.keys() == Set(1) and allInvariants)
      // Open nested subdirectory `SUB_DIR` via handle 1 -> handle 2.
      .then(folderOpenSubdirectory(1, RelValid(SUB_DIR)))
      .then(deliverPendingEvent)
      .expect(handles.get(2).kind == FolderHandle and handles.get(2).node == SUB_DIR and allInvariants)
      // Write a new file inside `SUB_DIR` via handle 2 -> handle 3.
      .then(folderWriteBytes(2, RelValid(SUB_FILE2), 10, FailIfExists))
      .then(deliverPendingEvent)
      .expect(fs.get(SUB_FILE2).kind == RegularFile and fs.get(SUB_FILE2).content == 10 and allInvariants)
      // Read the newly created file handle 3.
      .then(fileRead(3))
      .expect(lastOutcome == OpOk and allInvariants)
      // Release handles 2 and 3 so we can paginate listing of `ROOT_A` (handle 1).
      .then(rocReleaseBox(2))
      .then(rocReleaseBox(3))
      .then(collectReleased)
      .expect(handles.keys() == Set(1) and allInvariants)
      // Paginated children listing of `ROOT_A` skips reparse points (bit 1 = 2) and truncates (bit 0 = 1).
      .then(folderList(1, true, 1, 0))
      .then(deliverPendingEvent)
      .expect(lastOutcome == OpOk and lastListCount == 1 and lastListFlags == 3 and allInvariants)
      // Second page starting after `FILE_A1` (rank 1) returns `HARDLINK_FILE` (rank 3).
      .then(folderList(1, true, 1, 1))
      .then(deliverPendingEvent)
      .expect(lastOutcome == OpOk and lastListCount == 1 and allInvariants)

  /// `FailIfExists` refuses to overwrite existing files in `write_bytes`,
  /// `copy_file`, and `rename_file`, leaving targets untouched; `Overwrite` succeeds.
  run failIfExistsRefusalUntouchedTest =
    init
      .then(pickerOpenFolder(ROOT_A))
      .then(deliverPendingEvent)
      // `FILE_A1` exists with content 1 -> `FailIfExists` refuses and leaves content 1.
      .then(folderWriteBytes(1, RelValid(FILE_A1), 30, FailIfExists))
      .expect(lastOutcome == OpDenied and fs.get(FILE_A1).content == 1 and handles.keys().size() == 1 and allInvariants)
      // `copy_file` from `SUB_FILE1` onto `FILE_A1` with `FailIfExists` refuses.
      .then(folderCopyFile(1, RelValid(SUB_FILE1), RelValid(FILE_A1), FailIfExists))
      .expect(lastOutcome == OpDenied and fs.get(FILE_A1).content == 1 and fs.get(SUB_FILE1).content == 2 and allInvariants)
      // `rename_file` from `SUB_FILE1` onto `FILE_A1` with `FailIfExists` refuses.
      .then(folderRenameFile(1, RelValid(SUB_FILE1), RelValid(FILE_A1), FailIfExists))
      .expect(lastOutcome == OpDenied and fs.get(FILE_A1).content == 1 and fs.get(SUB_FILE1).kind == RegularFile and allInvariants)
      // `Overwrite` replaces `FILE_A1` cleanly and mints handle 2.
      .then(folderWriteBytes(1, RelValid(FILE_A1), 30, Overwrite))
      .then(deliverPendingEvent)
      .expect(lastOutcome == OpOk and fs.get(FILE_A1).content == 30 and handles.keys().size() == 2 and allInvariants)

  /// Traversal (`..`), reserved syntax, reparse points, sibling subtree targets,
  /// and hard-linked files are rejected cleanly without mutating disk or leaking handles.
  run traversalReparseAndHardlinkRejectionTest =
    init
      .then(pickerOpenFolder(ROOT_A))
      .then(deliverPendingEvent)
      .then(folderOpenSubdirectory(1, RelTraversal))
      .expect(lastOutcome == OpDenied and handles.keys().size() == 1 and allInvariants)
      .then(folderOpenFile(1, RelInvalidSyntax))
      .expect(lastOutcome == OpDenied and handles.keys().size() == 1 and allInvariants)
      .then(folderOpenSubdirectory(1, RelValid(REPARSE_DIR)))
      .expect(lastOutcome == OpDenied and handles.keys().size() == 1 and allInvariants)
      .then(folderOpenFile(1, RelValid(REPARSE_FILE)))
      .expect(lastOutcome == OpDenied and handles.keys().size() == 1 and allInvariants)
      .then(folderWriteBytes(1, RelValid(OUTSIDE_FILE), 20, Overwrite))
      .expect(lastOutcome == OpDenied and fs.get(OUTSIDE_FILE).content == 99 and allInvariants)
      .then(folderWriteBytes(1, RelValid(HARDLINK_FILE), 20, Overwrite))
      .expect(lastOutcome == OpDenied and fs.get(HARDLINK_FILE).content == 7 and allInvariants)
      .then(folderDeleteFile(1, RelValid(HARDLINK_FILE)))
      .expect(lastOutcome == OpDenied and fs.get(HARDLINK_FILE).kind == RegularFile and allInvariants)
      .then(directOpenFolder(PathInvalid))
      .expect(lastOutcome == OpDenied and handles.keys().size() == 1 and allInvariants)
      .then(directOpenFile(PathNode(REPARSE_FILE)))
      .expect(lastOutcome == OpDenied and handles.keys().size() == 1 and allInvariants)

  /// Reaching `MAX_HANDLES` refuses handle-minting opens AND mutating writes
  /// BEFORE touching the filesystem (zero mutation, zero leak), while handle-free
  /// `delete_file` still succeeds; dropping an undelivered `Event::Files` frees slots.
  run handleCeilingRefusalWithoutLeakTest =
    init
      .then(pickerOpenFolder(ROOT_A))
      .then(deliverPendingEvent)
      .then(folderOpenFile(1, RelValid(FILE_A1)))
      .then(deliverPendingEvent)
      .then(folderOpenSubdirectory(1, RelValid(SUB_DIR)))
      .then(deliverPendingEvent)
      .then(folderOpenFile(1, RelValid(SUB_FILE1)))
      // Leave the 4th Event::Files undelivered in `pendingEvents` -> table is now FULL (4/4).
      .expect(handles.keys().size() == MAX_HANDLES and remainingHandles == 0 and allInvariants)
      // Handle-minting open and writes are refused WITHOUT touching disk.
      .then(pickerOpenFile(FILE_A1))
      .expect(lastOutcome == OpDenied and handles.keys().size() == MAX_HANDLES and allInvariants)
      .then(folderWriteBytes(1, RelValid(FILE_A1), 30, Overwrite))
      .expect(lastOutcome == OpDenied and fs.get(FILE_A1).content == 1 and allInvariants)
      .then(folderCreateDir(1, RelValid(NEW_DIR)))
      .expect(lastOutcome == OpDenied and fs.get(NEW_DIR).kind == Absent and allInvariants)
      // `delete_file` needs no new handle slot, so it still succeeds at ceiling.
      .then(folderDeleteFile(1, RelValid(SUB_FILE1)))
      .expect(lastOutcome == OpOk and fs.get(SUB_FILE1).kind == Absent and allInvariants)
      // Dropping the undelivered `Event::Files` reclaims handle 4 cleanly (`FileHandles::drop`).
      .then(dropPendingEvent)
      .expect(handles.keys().size() == MAX_HANDLES - 1 and remainingHandles == 1 and allInvariants)
      // Now `create_dir` succeeds and mints handle 5.
      .then(folderCreateDir(1, RelValid(NEW_DIR)))
      .then(deliverPendingEvent)
      .expect(lastOutcome == OpOk and fs.get(NEW_DIR).kind == Directory and handles.keys().size() == MAX_HANDLES and allInvariants)

  /// Persisted folder bookmark save, deduplication, file-handle rejection,
  /// reopen after release, and refusal if target is replaced by a reparse point.
  run bookmarkSaveAndReopenTest =
    init
      .then(pickerOpenFolder(ROOT_A))
      .then(deliverPendingEvent)
      .then(folderCreateDir(1, RelValid(NEW_DIR)))
      .then(deliverPendingEvent)
      .then(folderOpenFile(1, RelValid(FILE_A1)))
      .then(deliverPendingEvent)
      // Bookmarking a regular file handle is refused.
      .then(folderBookmark(3))
      .expect(lastOutcome == OpDenied and bookmarks.keys().size() == 0 and allInvariants)
      // Bookmarking the granted `NEW_DIR` folder handle succeeds and deduplicates.
      .then(folderBookmark(2))
      .expect(lastOutcome == OpOk and bookmarks.keys() == Set(1) and bookmarks.get(1) == NEW_DIR and allInvariants)
      .then(folderBookmark(2))
      .expect(lastOutcome == OpOk and bookmarks.keys() == Set(1) and allInvariants)
      // Release all live handles, then reopen via bookmark token 1.
      .then(shutdownHost)
      .expect(handles.keys() == Set() and allInvariants)
      .then(openBookmark(1))
      .then(deliverPendingEvent)
      .expect(lastOutcome == OpOk and handles.get(4).node == NEW_DIR and handles.get(4).fromBookmark and allInvariants)
      // Unknown bookmark token is refused.
      .then(openBookmark(99))
      .expect(lastOutcome == OpDenied and allInvariants)
      // If `NEW_DIR` is externally replaced by a reparse point, reopening the bookmark is refused.
      .then(envSwapNewDirToReparse)
      .then(openBookmark(1))
      .expect(lastOutcome == OpDenied and allInvariants)

  /// Save As exclusive creation, overwrite confirmation/decline, and TOCTOU
  /// refusal on late arrival, hard-link addition, and parent directory replacement.
  run saveAsExclusiveCreateAndToctouTest =
    init
      .then(pickerOpenFile(FILE_A1))
      .then(deliverPendingEvent)
      // 1. Bind `SaveNew` on absent `FILE_A2`, then an external late arrival appears -> commit refuses!
      .then(saveAsBind(1, FILE_A2, false))
      .expect(lastOutcome == OpOk and fs.get(FILE_A2).kind == Absent and allInvariants)
      .then(envLateArrival(FILE_A2, 30))
      .then(saveAsCommit)
      .expect(lastOutcome == OpDenied and fs.get(FILE_A2).content == 30 and pendingSave == NoSave and allInvariants)
      // 2. Exclusive create on fresh `SUB_FILE2` succeeds cleanly.
      .then(saveAsBind(1, SUB_FILE2, false))
      .then(saveAsCommit)
      .expect(lastOutcome == OpOk and fs.get(SUB_FILE2).kind == RegularFile and fs.get(SUB_FILE2).content == 1 and allInvariants)
      // 3. Declining overwrite confirmation on existing `FILE_A2` leaves it untouched.
      .then(saveAsBind(1, FILE_A2, false))
      .expect(lastOutcome == OpDenied and pendingSave == NoSave and fs.get(FILE_A2).content == 30 and allInvariants)
      // 4. Confirming overwrite on `FILE_A2`, then external hard-link added before commit -> commit refuses!
      .then(saveAsBind(1, FILE_A2, true))
      .then(envAddHardLink(FILE_A2))
      .then(saveAsCommit)
      .expect(lastOutcome == OpDenied and fs.get(FILE_A2).content == 30 and allInvariants)
      // 5. Confirming overwrite on `SUB_FILE1`, then parent `SUB_DIR` replaced -> commit refuses!
      .then(saveAsBind(1, SUB_FILE1, true))
      .then(envReplaceDir(SUB_DIR))
      .then(saveAsCommit)
      .expect(lastOutcome == OpDenied and fs.get(SUB_FILE1).content == 2 and allInvariants)
      // 6. Confirmed overwrite on clean single-link `SUB_FILE2` succeeds.
      .then(saveAsBind(1, SUB_FILE2, true))
      .then(saveAsCommit)
      .expect(lastOutcome == OpOk and fs.get(SUB_FILE2).content == 1 and allInvariants)

  /// Released and revoked handle IDs can never authorize reads, writes, opens,
  /// Save As exports, or bookmarks.
  run staleHandleRejectionAndReclaimTest =
    init
      .then(pickerOpenFolder(ROOT_A))
      .then(deliverPendingEvent)
      .then(folderOpenFile(1, RelValid(FILE_A1)))
      .then(deliverPendingEvent)
      // Drop both handles in Roc and reclaim them.
      .then(rocReleaseBox(1))
      .then(rocReleaseBox(2))
      // Even before `collectReleased`, handles in `releasedQueue` cannot authorize operations.
      .then(folderWriteBytes(1, RelValid(FILE_A2), 10, FailIfExists))
      .expect(lastOutcome == OpDenied and fs.get(FILE_A2).kind == Absent and allInvariants)
      .then(fileRead(2))
      .expect(lastOutcome == OpDenied and allInvariants)
      // Reclaim both handles into `revokedHandles`.
      .then(collectReleased)
      .expect(handles.keys() == Set() and revokedHandles == Set(1, 2) and allInvariants)
      // Revoked handles remain permanently rejected across all operations.
      .then(folderOpenFile(1, RelValid(FILE_A1)))
      .expect(lastOutcome == OpDenied and allInvariants)
      .then(folderBookmark(1))
      .expect(lastOutcome == OpDenied and bookmarks.keys() == Set() and allInvariants)
      .then(saveAsBind(2, FILE_A2, false))
      .expect(lastOutcome == OpDenied and pendingSave == NoSave and allInvariants)
      .then(folderWriteFile(1, 2, RelValid(FILE_A2), Overwrite))
      .expect(lastOutcome == OpDenied and fs.get(FILE_A2).kind == Absent and allInvariants)
}
