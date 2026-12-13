//
// We've been using io.async() to launch tasks. But there's a
// stronger variant: io.concurrent().
//
// The difference:
//
//   io.async():
//     * The function MAY run on a separate unit of concurrency,
//       or it may run immediately on the caller (synchronously).
//     * Never fails - if no concurrency is available, it just
//       runs the function right away.
//     * More portable, works with all Io backends.
//
//   io.concurrent():
//     * GUARANTEES a separate unit of concurrency.
//     * Can fail with error.ConcurrencyUnavailable if resources
//       are exhausted or the backend doesn't support it.
//     * Use when you NEED the task to run independently of the
//       caller.
//
// What is a "unit of concurrency"? That depends on the backend!
// The Threaded backend uses OS threads. But the Evented backends
// (Uring, Kqueue, Dispatch) use M:N green threads / fibers,
// which can provide concurrency even on a SINGLE OS thread.
// Your code doesn't need to know the difference.
//
// Because concurrent() can fail, you must handle the error:
//
//     var future = try io.concurrent(myFn, .{args});
//     defer _ = future.cancel(io);
//     const result = future.await(io);
//
// concurrent() is also available on groups:
//
//     var group: std.Io.Group = .init;
//     defer group.cancel(io);
//     try group.concurrent(io, myFn, .{args});
//     try group.await(io);
//
// Let's try a slightly simplified example from signal processing:
// Suppose we're looking for the beginning of a signal above the noise
// level. We know there is only one signal in the data, and to keep
// things simple, we assume it doesn't cross the border between the
// two halves.
// To do this, we compare each entry from beginning to end with
// the threshold. To speed things up a bit, we split the data into
// two halves and have two parallel workers search for them.
// Whichever finds the beginning first "wins" and thus ends the other one.
//
// As I said, this is a simplified explanation,
// but in practice it's done more or less like this.
//
const std = @import("std");
const Io = std.Io;
const print = std.debug.print;

const SearchResult = struct {
    found: bool,
    worker_id: u8 = 0,
    index: usize = 0,
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;

    const data = [_]u32{ 10, 23, 45, 67, 12, 69, 3, 54, 69, 42, 68, 56, 71, 79, 79, 75, 70, 77 };
    const threshold = 70;
    const chunks = 2;
    const chunk_size = data.len / chunks;

    // A queue with space for one result.
    var buf: [1]SearchResult = undefined;
    var queue = Io.Queue(SearchResult).init(&buf);

    // A group for the two workers
    var group: Io.Group = .init;
    defer group.cancel(io);

    // We want to launch the two workers to run *concurrently*!
    inline for (0..chunks) |i| {
        ???(io, searchThreshold, .{ io, data[chunk_size * i .. chunk_size * (i + 1)], threshold, chunk_size * i, i, &queue });
    }

    var found = false;
    var winning_worker: u8 = 0;
    var signal_start: usize = data.len;

    // Now we are collecting the results from the workers.
    // Whichever finds the signal wins!
    for (0..chunks) |_| {
        const result = queue.getOne(io) catch break;
        if (result.found) {
            found = true;
            winning_worker = result.worker_id;
            signal_start = result.index;
            group.cancel(io);
            queue.close(io);
        }
    }

    if (found) {
        print("Worker {} found signal start over threshold at index {}!\n", .{ winning_worker, signal_start });
    } else {
        print("No worker found the start of the signal.\n", .{});
    }
}

fn searchThreshold(
    io: Io,
    slice: []const u32,
    threshold: u32,
    base_offset: usize,
    worker_id: u8,
    queue: *Io.Queue(SearchResult),
) void {
    for (slice, 0..) |val, i| {
        // This sleep is not just for making the task take longer for the demonstration.
        // Here it also acts as buffer time for the second worker to spin up, since the
        // task is so short that whichever started first would finish before the other.
        // But it also acts as a cancellation point, so when a worker finds the signal,
        // the other worker doesn't continue the work!
        // To add a cancellation point without sleeping, we can call
        // io.checkCancel() catch { ... }; for the same effect!
        io.sleep(.fromMilliseconds(100), .awake) catch {
            // Uncomment this to see how the workers communicate finding the solution!
            // print("Worker {}: The other worker found the signal! Finishing my work!\n", .{worker_id});
            return;
        };

        // To see how the cancellation works, you can uncomment this to view the
        // work of the workers and then comment out the sleep.
        // Then place back the sleep and see the workers coordinate the search!
        // print("Worker {}: Checking val: {}\n", .{ worker_id, val });

        if (val >= threshold) {
            queue.putOne(io, .{
                .found = true,
                .worker_id = worker_id,
                .index = base_offset + i,
            }) catch return;
            return;
        }
    }

    // Nothing found
    queue.putOne(io, .{ .found = false }) catch return;
}
