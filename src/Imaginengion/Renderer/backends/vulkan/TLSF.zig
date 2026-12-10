//! TLSF (two-level segregated fit): hands out ranges inside chunks of memory it never touches, the GPU memory GPU Keep
//! takes from the driver (VulkanKeep). Offsets and sizes only, no Vulkan, so it is tested on its own
//! (Tests/Renderer/TLSFTests.zig).
//!
//! Every range, handed out or free, is a Node with an id from a SparseSet (Core/SparseSet.zig, the ECS's storage): the
//! id carries a generation like an entity's, so a range handed out is known by its id, and an old copy of that id is
//! caught. A range handed out is Used. Free makes it Waiting: the GPU may still read it, so it stays out of reach until
//! Release, once the GPU is done, makes it Free and merges it with the free ranges either side of it. A range made Used
//! always gets a fresh id, so a copy kept from before is caught even once the memory is someone else's.
//!
//! Free ranges sit in bins by size, each bin a list: the first level is the size's power of two, the second splits each
//! power into SL_COUNT steps. A bit per bin says it holds something, so finding a range big enough is two bit scans,
//! the same time however many ranges there are. Ranges next to each other in memory are linked, so merging and growing
//! in place look at the neighbours straight away.
const std = @import("std");
const SparseSet = @import("../../../Core/SparseSet.zig").SparseSet;

const TLSF = @This();

/// A node's id: a slot and a generation, like an entity's
pub const Id = u32;
/// No node: the end of a list, or no neighbour there
pub const NONE: Id = std.math.maxInt(Id);
const Nodes = SparseSet(Id, u20, Node, true);
/// The last slot is NONE's
const MAX_NODES = std.math.maxInt(u20);

/// Every size and offset is a whole number of these. Covers what Vulkan asks of a buffer bound for shaders
/// (minStorageBufferOffsetAlignment is at most 256); anything asking more is placed with padding in front
pub const GRAIN: u64 = 256;
const SL_LOG2 = 4;
const SL_COUNT = 1 << SL_LOG2;
/// Enough for ranges of 2^40 grains: far past any GPU
const FL_COUNT = 40;

pub const State = enum(u8) {
    /// handed out
    Used,
    /// freed, the GPU maybe still reading it
    Waiting,
    /// in a bin, to be handed out
    Free,
};

pub const Node = struct {
    Offset: u64,
    Size: u64,
    Chunk: u32,
    State: State,
    /// the caller's own number for a Used range (VulkanKeep: its GPUCounts group)
    Tag: u32 = 0,
    /// the ranges either side in memory, in the same chunk
    PrevInMemory: Id = NONE,
    NextInMemory: Id = NONE,
    /// the ranges either side in its bin, while Free
    PrevFree: Id = NONE,
    NextFree: Id = NONE,
};

/// A range handed out
pub const Placement = struct {
    Id: Id,
    Chunk: u32,
    Offset: u64,
    Size: u64,
};

pub const Chunk = struct {
    Size: u64 = 0,
    /// what Used and Waiting ranges take of it
    Used: u64 = 0,
    Live: bool = false,
};

mAllocator: std.mem.Allocator,
mNodes: Nodes = .empty,
/// The slot a new id takes once the free ids run out
mNextId: Id = 0,
mChunks: std.ArrayList(Chunk) = .empty,
/// A bit per first level that has a bin holding something
mFirstLevel: u64 = 0,
/// A bit per bin holding something, per first level
mSecondLevel: [FL_COUNT]u16 = @splat(0),
/// Each bin's first free range
mHeads: [FL_COUNT][SL_COUNT]Id = @splat(@splat(NONE)),

/// `allocator` holds the nodes and chunks (CPU memory)
pub fn Init(allocator: std.mem.Allocator) TLSF {
    return .{ .mAllocator = allocator };
}

pub fn Deinit(self: *TLSF) void {
    self.mNodes.Deinit(self.mAllocator);
    self.mChunks.deinit(self.mAllocator);
    self.* = Init(self.mAllocator);
}

/// A new chunk of `size` bytes (rounded down to GRAIN), all of it one free range. Returns its number, which Placements
/// carry: the caller keeps what memory it is under that number
pub fn AddChunk(self: *TLSF, size: u64) !u32 {
    const rounded = size / GRAIN * GRAIN;
    std.debug.assert(rounded > 0);
    const chunk: u32 = for (self.mChunks.items, 0..) |existing, i| {
        if (!existing.Live) break @intCast(i);
    } else blk: {
        try self.mChunks.append(self.mAllocator, .{});
        break :blk @intCast(self.mChunks.items.len - 1);
    };
    errdefer if (chunk == self.mChunks.items.len - 1) {
        _ = self.mChunks.pop();
    };
    const id = try self.NewNode(.{ .Offset = 0, .Size = rounded, .Chunk = chunk, .State = .Free });
    self.mChunks.items[chunk] = .{ .Size = rounded, .Live = true };
    self.InsertFree(id);
    return chunk;
}

/// Takes away `chunk`, which must hold nothing (Used 0), so its memory can go back to the driver
pub fn RemoveChunk(self: *TLSF, chunk: u32) void {
    const info = &self.mChunks.items[chunk];
    std.debug.assert(info.Live and info.Used == 0);
    const whole = self.WholeChunkNode(chunk);
    self.RemoveFree(whole);
    self.mNodes.Remove(whole);
    info.* = .{};
}

pub fn ChunkOf(self: *const TLSF, chunk: u32) Chunk {
    return self.mChunks.items[chunk];
}

pub fn ChunkCount(self: *const TLSF) usize {
    return self.mChunks.items.len;
}

/// A range of at least `size` bytes, its offset a multiple of `alignment` (a power of two). Null when no chunk has room:
/// add one and ask again. Only fails for want of CPU memory for the nodes
pub fn Alloc(self: *TLSF, size: u64, alignment: u64) !?Placement {
    std.debug.assert(size > 0 and std.math.isPowerOfTwo(alignment));
    const units = Units(size);
    //a range found for more than asked can always fit the padding the alignment needs in front of it
    const search = if (alignment > GRAIN) units + alignment / GRAIN - 1 else units;
    const found = self.FindFree(search) orelse return null;
    return try self.Take(found, units * GRAIN, alignment);
}

/// The whole of `chunk`, which must be empty, as one range: for a request given memory of its own
pub fn AllocWhole(self: *TLSF, chunk: u32) !Placement {
    std.debug.assert(self.mChunks.items[chunk].Used == 0);
    const whole = self.WholeChunkNode(chunk);
    return self.Take(whole, self.mChunks.items[chunk].Size, GRAIN);
}

/// The node `id` names, or null if it names none any more (an old copy)
pub fn Lookup(self: *const TLSF, id: Id) ?Node {
    if (id == NONE or !self.mNodes.HasSparse(id)) return null;
    return self.mNodes.GetValueBySparse(id).*;
}

pub fn SetTag(self: *TLSF, id: Id, tag: u32) void {
    self.mNodes.GetValueBySparse(id).Tag = tag;
}

/// A Used range freed: Waiting until Release. error.StaleBlock when `id` names no Used range: an old copy, or one freed
/// already. Returns the range as it was
pub fn Free(self: *TLSF, id: Id) !Node {
    const node = try self.UsedNode(id);
    node.State = .Waiting;
    return node.*;
}

/// A Waiting range made Free, merged with the free ranges either side
pub fn Release(self: *TLSF, id: Id) void {
    var node = self.mNodes.GetValueBySparse(id);
    std.debug.assert(node.State == .Waiting);
    self.mChunks.items[node.Chunk].Used -= node.Size;

    const prev = node.PrevInMemory;
    if (prev != NONE and self.mNodes.GetValueBySparse(prev).State == .Free) {
        self.RemoveFree(prev);
        const before = self.mNodes.GetValueBySparse(prev).*;
        node = self.mNodes.GetValueBySparse(id);
        node.Offset = before.Offset;
        node.Size += before.Size;
        self.Link(before.PrevInMemory, id);
        self.mNodes.Remove(prev);
        node = self.mNodes.GetValueBySparse(id);
    }
    const next = node.NextInMemory;
    if (next != NONE and self.mNodes.GetValueBySparse(next).State == .Free) {
        self.RemoveFree(next);
        const after = self.mNodes.GetValueBySparse(next).*;
        node = self.mNodes.GetValueBySparse(id);
        node.Size += after.Size;
        self.Link(id, after.NextInMemory);
        self.mNodes.Remove(next);
        node = self.mNodes.GetValueBySparse(id);
    }
    node.State = .Free;
    self.InsertFree(id);
}

/// Grows the Used range `id` to at least `size` bytes where it is, taking from the free range after it. False when that
/// one isn't free or isn't big enough: nothing changes then. error.StaleBlock as Free. Returns the bytes added
pub fn Grow(self: *TLSF, id: Id, size: u64) !?u64 {
    const node = try self.UsedNode(id);
    const wanted = Units(size) * GRAIN;
    if (wanted <= node.Size) return 0;
    const take = wanted - node.Size;
    const next = node.NextInMemory;
    if (next == NONE) return null;
    const after = self.mNodes.GetValueBySparse(next);
    if (after.State != .Free or after.Size < take) return null;

    self.RemoveFree(next);
    const rest = after.*;
    if (rest.Size == take) {
        self.Link(id, rest.NextInMemory);
        self.mNodes.Remove(next);
    } else {
        after.Offset += take;
        after.Size -= take;
        self.InsertFree(next);
    }
    const grown = self.mNodes.GetValueBySparse(id);
    grown.Size = wanted;
    self.mChunks.items[grown.Chunk].Used += take;
    return take;
}

/// Shrinks the Used range `id` to `size` bytes (rounded up to GRAIN) where it is. The end cut off is a Waiting range of
/// its own, the GPU maybe still reading it, whose id is returned to Release later; null when nothing was cut off.
/// error.StaleBlock as Free
pub fn Shrink(self: *TLSF, id: Id, size: u64) !?Id {
    const node = try self.UsedNode(id);
    const kept = @max(GRAIN, Units(size) * GRAIN);
    if (kept >= node.Size) return null;
    const cut = node.*;
    const tail = try self.NewNode(.{ .Offset = cut.Offset + kept, .Size = cut.Size - kept, .Chunk = cut.Chunk, .State = .Waiting });
    self.Link(tail, cut.NextInMemory);
    self.Link(id, tail);
    self.mNodes.GetValueBySparse(id).Size = kept;
    return tail;
}

/// How many ranges are handed out (Used) now, for a leak check
pub fn UsedCount(self: *const TLSF) usize {
    var count: usize = 0;
    for (self.mNodes.mValues.items) |node| {
        if (node.State == .Used) count += 1;
    }
    return count;
}

//==================================inside==================================

fn Units(bytes: u64) u64 {
    return std.math.divCeil(u64, bytes, GRAIN) catch unreachable;
}

const Bin = struct { Fl: usize, Sl: usize };

/// The bin a free range of `units` grains goes in: the first level is its power of two (0 for the smallest, which are
/// one grain apart), the second the SL_COUNT steps within it
fn BinOf(units: u64) Bin {
    if (units < SL_COUNT) return .{ .Fl = 0, .Sl = @intCast(units) };
    const f: usize = 63 - @clz(units);
    return .{ .Fl = f - SL_LOG2 + 1, .Sl = @intCast((units >> @intCast(f - SL_LOG2)) - SL_COUNT) };
}

/// The first free range at least `units` grains big: from the first bin whose every range is that big, so whatever it
/// finds fits without looking at its size
fn FindFree(self: *const TLSF, units: u64) ?Id {
    var rounded = units;
    if (units >= SL_COUNT) {
        const f: u6 = @intCast(63 - @clz(units));
        rounded += (@as(u64, 1) << (f - SL_LOG2)) - 1;
    }
    const bin = BinOf(rounded);
    if (bin.Fl >= FL_COUNT) return null;

    var fl = bin.Fl;
    var sl_map = self.mSecondLevel[fl] & (~@as(u16, 0) << @intCast(bin.Sl));
    if (sl_map == 0) {
        if (fl + 1 >= 64) return null;
        const fl_map = self.mFirstLevel & (~@as(u64, 0) << @intCast(fl + 1));
        if (fl_map == 0) return null;
        fl = @ctz(fl_map);
        sl_map = self.mSecondLevel[fl];
    }
    return self.mHeads[fl][@ctz(sl_map)];
}

/// Hands out `size` bytes of the free range `id` at the first offset that is a multiple of `alignment`, with fresh ids:
/// the padding in front and the rest after go back in bins as free ranges of their own
fn Take(self: *TLSF, id: Id, size: u64, alignment: u64) !Placement {
    const free = self.mNodes.GetValueBySparse(id).*;
    std.debug.assert(free.State == .Free);
    const offset = std.mem.alignForward(u64, free.Offset, alignment);
    const pad = offset - free.Offset;
    std.debug.assert(pad + size <= free.Size);
    const rest = free.Size - pad - size;

    //the padding and rest nodes are made before anything changes, so running out of memory for one leaves everything as
    //it was. The used one then takes the slot of the free one, just removed, which never needs memory
    const pad_node = if (pad > 0) try self.NewNode(.{ .Offset = free.Offset, .Size = pad, .Chunk = free.Chunk, .State = .Free }) else NONE;
    errdefer if (pad_node != NONE) self.mNodes.Remove(pad_node);
    const rest_node = if (rest > 0) try self.NewNode(.{ .Offset = offset + size, .Size = rest, .Chunk = free.Chunk, .State = .Free }) else NONE;
    self.RemoveFree(id);
    self.mNodes.Remove(id);
    const used = self.NewNode(.{ .Offset = offset, .Size = size, .Chunk = free.Chunk, .State = .Used }) catch unreachable;

    var first = used;
    var last = used;
    if (pad_node != NONE) {
        first = pad_node;
        self.Link(first, used);
        self.InsertFree(first);
    }
    if (rest_node != NONE) {
        last = rest_node;
        self.Link(used, last);
        self.InsertFree(last);
    }
    self.Link(free.PrevInMemory, first);
    self.Link(last, free.NextInMemory);
    self.mChunks.items[free.Chunk].Used += size;
    return .{ .Id = used, .Chunk = free.Chunk, .Offset = offset, .Size = size };
}

/// The node of a Used range, or error.StaleBlock
fn UsedNode(self: *TLSF, id: Id) !*Node {
    if (id == NONE or !self.mNodes.HasSparse(id)) return error.StaleBlock;
    const node = self.mNodes.GetValueBySparse(id);
    if (node.State != .Used) return error.StaleBlock;
    return node;
}

/// The one free range covering all of `chunk`, which holds nothing
fn WholeChunkNode(self: *const TLSF, chunk: u32) Id {
    const size = self.mChunks.items[chunk].Size;
    const bin = BinOf(size / GRAIN);
    var id = self.mHeads[bin.Fl][bin.Sl];
    while (id != NONE) {
        const node = self.mNodes.GetValueBySparse(id);
        if (node.Chunk == chunk and node.Size == size) return id;
        id = node.NextFree;
    }
    unreachable;
}

/// A node with a fresh id, reusing the slot freed last
fn NewNode(self: *TLSF, node: Node) !Id {
    if (self.mNodes.AddValueToFreeID(node)) |id| return id;
    std.debug.assert(self.mNextId < MAX_NODES);
    const id = self.mNextId;
    _ = try self.mNodes.AddValue(self.mAllocator, id, node);
    self.mNextId += 1;
    return id;
}

/// Makes `before` and `after` neighbours in memory; either may be NONE
fn Link(self: *TLSF, before: Id, after: Id) void {
    if (before != NONE) self.mNodes.GetValueBySparse(before).NextInMemory = after;
    if (after != NONE) self.mNodes.GetValueBySparse(after).PrevInMemory = before;
}

fn InsertFree(self: *TLSF, id: Id) void {
    const node = self.mNodes.GetValueBySparse(id);
    std.debug.assert(node.State == .Free);
    const bin = BinOf(node.Size / GRAIN);
    const head = self.mHeads[bin.Fl][bin.Sl];
    node.PrevFree = NONE;
    node.NextFree = head;
    if (head != NONE) self.mNodes.GetValueBySparse(head).PrevFree = id;
    self.mHeads[bin.Fl][bin.Sl] = id;
    self.mSecondLevel[bin.Fl] |= @as(u16, 1) << @intCast(bin.Sl);
    self.mFirstLevel |= @as(u64, 1) << @intCast(bin.Fl);
}

fn RemoveFree(self: *TLSF, id: Id) void {
    const node = self.mNodes.GetValueBySparse(id);
    std.debug.assert(node.State == .Free);
    const bin = BinOf(node.Size / GRAIN);
    if (node.PrevFree != NONE) {
        self.mNodes.GetValueBySparse(node.PrevFree).NextFree = node.NextFree;
    } else {
        self.mHeads[bin.Fl][bin.Sl] = node.NextFree;
    }
    if (node.NextFree != NONE) self.mNodes.GetValueBySparse(node.NextFree).PrevFree = node.PrevFree;
    node.PrevFree = NONE;
    node.NextFree = NONE;
    if (self.mHeads[bin.Fl][bin.Sl] == NONE) {
        self.mSecondLevel[bin.Fl] &= ~(@as(u16, 1) << @intCast(bin.Sl));
        if (self.mSecondLevel[bin.Fl] == 0) self.mFirstLevel &= ~(@as(u64, 1) << @intCast(bin.Fl));
    }
}
