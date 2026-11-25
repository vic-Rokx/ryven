//! `/wal`: where this server's write-ahead log goes, from `GET /stats/wal`,
//! `/stats/replicas` and `/stats/slots`: whether it is archived (and when
//! it last was, or failed), the replicas streaming it and how far behind
//! each replays, and the slots holding it for a consumer. Read from
//! Postgres's statistics, so a backup Postgres is not told of (a nightly
//! `pg_dump`, a provider's snapshot) does not show. Nothing here changes
//! the server; a slot to drop opens in the editor.
const std = @import("std");
const Vapor = @import("vapor");
const Text = Vapor.Text;
const Box = Vapor.Box;
const Row = Vapor.Row;
const Stack = Vapor.Stack;
const Icon = Vapor.Icon;
const Button = Vapor.Button;
const backend = @import("../backend.zig");
const Overview = @import("Overview.zig");
const QueryStore = @import("QueryStore.zig");
const Theme = Overview.Theme;
const Answer = Overview.Answer;
const text = Overview.text;
const int = Overview.int;
const float = Overview.float;
const bytes = Overview.bytes;
const ago = Overview.ago;
const mono = "IBM Plex Mono,monospace";

var wal: Overview.Section = .{ .path = "/stats/wal" };
var replicas: Overview.Section = .{ .path = "/stats/replicas" };
var slots: Overview.Section = .{ .path = "/stats/slots" };
const sections = [_]*Overview.Section{ &wal, &replicas, &slots };

/// An inactive slot holding this much WAL is called out.
const heavy_slot_bytes = 1 << 30;

pub fn init() void {
    for (sections) |section| section.arena = .init(Vapor.lib.allocator_global);
    Vapor.Page(.{ .route = "/wal" }, render, null);
}

fn load() void {
    for (sections) |section| {
        Vapor.fetch(backend.url(section.path), .{
            .method = .GET,
            .use_credentials = true,
        }).handle(Overview.Section.take, .{section});
    }
}

fn flag(a: Answer, row: []const std.json.Value, name: []const u8) bool {
    const v = a.get(row, name);
    return v == .bool and v.bool;
}

fn openInEditor(sql: []const u8) void {
    QueryStore.addQueryWith(sql);
    Vapor.navigate("/sql_editor");
}

pub fn render() void {
    Stack()
        .onMount(load, .{})
        .width(.percent(100))
        .padding(.all(28))
        .responsive(.mobile, .{ .padding = .all(16) })
        .spacing(40)
        .children({
        Row()
            .width(.percent(100))
            .layout(.x_between_center)
            .wrap(.wrap)
            .spacing(16)
            .children({
            Stack()
                .spacing(8)
                .children({
                Overview.Heading("WAL");
                Text("Where this server's write-ahead log goes: archived, for recovery to any moment; streamed to replicas; held for slots. Read from Postgres's statistics, so a backup it is not told of, such as a nightly pg_dump or a provider's snapshot, does not show here.")
                    .font(14, 300, Theme.text_muted)
                    .end();
            });
            Button(load, .{})
                .ariaLabel("Refresh")
                .layout(.center)
                .spacing(8)
                .padding(.xy(14, 8))
                .pointer()
                .background(.transparent)
                .border(.thin(.palette(.text_color)))
                .textColor(.palette(.text_color))
                .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
                .children({
                Icon(.arrow_clockwise).font(14, 400, null).end();
                Text("Refresh").font(14, 300, null).end();
            });
        });
        switch (wal.state) {
            .loading => Text("Loading…").font(14, 300, Theme.text_secondary).end(),
            .failed => |f| Overview.Problem(f.message),
            .ready => |a| if (a.rows.len > 0) Server(a, a.rows[0]),
        }
        Vapor.Spacer(64).end();
    });
}

fn Server(a: Answer, row: []const std.json.Value) void {
    const in_recovery = flag(a, row, "in_recovery");
    const can_monitor = flag(a, row, "can_monitor");
    Box()
        .width(.percent(100))
        .wrap(.wrap)
        .spacing(28)
        .padding(.xy(0, 16))
        .border(.sharp(.{ .top = 1, .bottom = 1 }, .palette(.border_color_light)))
        .children({
        Overview.Total("This server", if (in_recovery) "Replica" else "Primary");
        Overview.Total("WAL level", text(a.get(row, "wal_level")));
        Overview.Total("WAL on disk", if (int(a.get(row, "wal_bytes"))) |b| bytes(b) else "–");
        Overview.Total("Replicas", rowCount(&replicas));
        Overview.Total("Slots", rowCount(&slots));
    });
    if (!can_monitor) Note("The dashboard's role is not in pg_monitor, so the WAL on disk and the replicas' details are hidden from it. GRANT pg_monitor TO it to see them.");
    Archiving(a, row, in_recovery);
    Replicas(a, row, in_recovery, can_monitor);
    Slots();
}

fn rowCount(section: *Overview.Section) []const u8 {
    return switch (section.state) {
        .ready => |a| Overview.count(@intCast(a.rows.len)),
        else => "–",
    };
}

// ── Archiving ───────────────────────────────────────────────────────────

const ArchiveState = enum { off, failing, waiting, working };

fn archiveState(a: Answer, row: []const std.json.Value) ArchiveState {
    if (std.mem.eql(u8, text(a.get(row, "archive_mode")), "off")) return .off;
    const archived = int(a.get(row, "seconds_since_archived"));
    const failed = int(a.get(row, "seconds_since_failure"));
    // A failure since the last success is the news; one before it is past.
    if (failed != null and (archived == null or failed.? < archived.?)) return .failing;
    return if (archived == null) .waiting else .working;
}

fn Archiving(a: Answer, row: []const std.json.Value, in_recovery: bool) void {
    const state = archiveState(a, row);
    Stack()
        .width(.percent(100))
        .spacing(16)
        .children({
        Overview.SectionHead("Archiving", "Each finished WAL file copied off the server: with a base backup, what restores it to any moment since.", null);
        switch (state) {
            .off => Block(
                "Off",
                if (in_recovery)
                    "A replica archives only with archive_mode = always; otherwise the primary's archive is the one that counts."
                else
                    "WAL is not archived, so this server can be restored only to its last full backup, if there is one. A tool such as pgBackRest or WAL-G archives it; it needs archive_mode = on, which takes a restart.",
                .palette(.border_color_light),
            ),
            .failing => Block(
                "Failing",
                Vapor.fmtln("{s} failed {s}, and {s} attempt{s} have failed since the statistics were reset. Postgres keeps every file not yet archived, so the disk fills until this works again.", .{
                    text(a.get(row, "last_failed_wal")),
                    ago(int(a.get(row, "seconds_since_failure"))),
                    Overview.count(int(a.get(row, "failed_count"))),
                    if (int(a.get(row, "failed_count")) == 1) "" else "s",
                }),
                .palette(.danger),
            ),
            .waiting => Block(
                "On, nothing archived yet",
                Vapor.fmtln("A file is archived once it is full{s}.", .{timeoutNote(a, row)}),
                .palette(.border_color_light),
            ),
            .working => {},
        }
        if (state != .off) {
            Box()
                .width(.percent(100))
                .wrap(.wrap)
                .spacing(28)
                .children({
                Overview.Total("Last archived", ago(int(a.get(row, "seconds_since_archived"))));
                Overview.Total("Archived", Overview.count(int(a.get(row, "archived_count"))));
                Overview.Total("Failed", Overview.count(int(a.get(row, "failed_count"))));
                Overview.Total("Counting since", ago(int(a.get(row, "seconds_since_reset"))));
            });
            Line("Last file", orDash(text(a.get(row, "last_archived_wal"))));
            Line("Command", command(a, row));
        }
    });
}

/// ", or after archive_timeout (30s)", when one is set.
fn timeoutNote(a: Answer, row: []const std.json.Value) []const u8 {
    const timeout = text(a.get(row, "archive_timeout"));
    if (timeout.len == 0 or std.mem.eql(u8, timeout, "0")) return "";
    return Vapor.fmtln(", or after archive_timeout ({s}) has passed", .{timeout});
}

fn command(a: Answer, row: []const std.json.Value) []const u8 {
    const library = text(a.get(row, "archive_library"));
    if (library.len > 0) return Vapor.fmtln("archive_library = {s}", .{library});
    const cmd = text(a.get(row, "archive_command"));
    return if (cmd.len > 0) cmd else "hidden from this role";
}

fn orDash(s: []const u8) []const u8 {
    return if (s.len > 0) s else "–";
}

// ── Replicas ────────────────────────────────────────────────────────────

fn Replicas(a: Answer, row: []const std.json.Value, in_recovery: bool, can_monitor: bool) void {
    Stack()
        .width(.percent(100))
        .spacing(16)
        .children({
        Overview.SectionHead("Replicas", if (in_recovery)
            "This server replays a primary's WAL: where from, and how far behind. Servers streaming from it in turn are beneath."
        else
            "The servers streaming this one's WAL, and how far behind each replays it.", null);
        if (in_recovery) {
            Box()
                .width(.percent(100))
                .wrap(.wrap)
                .spacing(28)
                .padding(.{ .top = 16 })
                .border(.sharp(.{ .top = 1 }, .palette(.text_color)))
                .children({
                Overview.Total("Streams from", orDash(text(a.get(row, "primary_host"))));
                Overview.Total("Receiver", orDash(text(a.get(row, "receiver_status"))));
                Overview.Total("Through slot", orDash(text(a.get(row, "primary_slot"))));
                Overview.Total("Replay behind", if (int(a.get(row, "replay_behind_bytes"))) |b| bytes(b) else "–");
                Overview.Total("Last replayed", if (int(a.get(row, "seconds_since_replay"))) |s| ago(s) else "–");
            });
        }
        switch (replicas.state) {
            .loading => Text("Loading…").font(14, 300, Theme.text_secondary).end(),
            .failed => |f| Overview.Problem(f.message),
            .ready => |r| if (r.rows.len == 0) {
                if (!in_recovery) Text("No replica streams from this server.").font(14, 300, Theme.text_secondary).end();
            } else {
                ReplicaGrid(r);
                if (!can_monitor) Text("Their addresses, states and lag need pg_monitor.").font(13, 300, Theme.text_muted).end();
            },
        }
    });
}

fn ReplicaGrid(answer: Answer) void {
    Overview.Grid(
        &.{ "Name", "Address", "State", "Mode", "Behind", "Lag", "Last reply" },
        &.{ 0, 130, 100, 70, 90, 70, 90 },
        answer,
        struct {
            fn cell(a: Answer, row: []const std.json.Value, i: usize) []const u8 {
                return switch (i) {
                    0 => orDash(text(a.get(row, "name"))),
                    1 => orDash(text(a.get(row, "address"))),
                    2 => orDash(text(a.get(row, "state"))),
                    3 => orDash(text(a.get(row, "sync_state"))),
                    4 => if (int(a.get(row, "behind_bytes"))) |b| bytes(b) else "–",
                    5 => if (float(a.get(row, "replay_lag_seconds"))) |s| Overview.duration(s) else "–",
                    else => if (int(a.get(row, "seconds_since_reply"))) |s| ago(s) else "–",
                };
            }
        }.cell,
    );
}

// ── Slots ───────────────────────────────────────────────────────────────

fn Slots() void {
    Stack()
        .width(.percent(100))
        .spacing(16)
        .children({
        Overview.SectionHead("Slots", "Each keeps the WAL its consumer has not had yet. One left inactive holds more every hour, until the disk fills or Postgres gives it up.", null);
        switch (slots.state) {
            .loading => Text("Loading…").font(14, 300, Theme.text_secondary).end(),
            .failed => |f| Overview.Problem(f.message),
            .ready => |a| if (a.rows.len == 0)
                Text("No replication slots.").font(14, 300, Theme.text_secondary).end()
            else {
                for (a.rows) |row| SlotProblem(a, row);
                SlotGrid(a);
            },
        }
    });
}

/// An inactive slot holding a lot, or one Postgres gave up on: what it
/// means, and the SQL that drops it, to open in the editor.
fn SlotProblem(a: Answer, row: []const std.json.Value) void {
    const name = text(a.get(row, "name"));
    const status = text(a.get(row, "wal_status"));
    const held = int(a.get(row, "retained_bytes")) orelse 0;
    const lost = std.mem.eql(u8, status, "lost");
    const heavy = !flag(a, row, "active") and held >= heavy_slot_bytes;
    if (!lost and !heavy) return;
    const drop = Vapor.fmtln("SELECT pg_drop_replication_slot('{s}');", .{name});
    Stack()
        .width(.percent(100))
        .spacing(10)
        .padding(.{ .top = 16 })
        .border(.sharp(.{ .top = 2 }, .palette(.danger)))
        .children({
        Text(Vapor.fmtln("{s} {s}", .{ name, if (lost) "is lost" else "is inactive" }))
            .fontFamily(mono)
            .font(15, 400, .palette(.text_color))
            .end();
        Text(if (lost)
            "Postgres removed WAL this slot still needed, so its consumer cannot resume from it. Drop it, and set the consumer up again."
        else
            Vapor.fmtln("Nothing is reading from it, and it holds {s} of WAL that Postgres cannot remove. Drop it if nothing will use it again.", .{bytes(held)}))
            .font(14, 300, Theme.text_muted)
            .end();
        Row()
            .layout(.left_center)
            .wrap(.wrap)
            .spacing(12)
            .children({
            Text(drop).fontFamily(mono).font(13, 300, .palette(.text_color)).end();
            Button(openInEditor, .{drop})
                .ariaLabel(Vapor.fmtln("Open dropping {s} in the editor", .{name}))
                .pointer()
                .background(.transparent)
                .padding(.all(0))
                .children({
                Text("Open in editor").font(13, 300, .palette(.text_color)).textDecoration(.underline).end();
            });
        });
    });
}

fn SlotGrid(answer: Answer) void {
    Overview.Grid(
        &.{ "Name", "Type", "Database", "Active", "Status", "Holds" },
        &.{ 0, 130, 110, 70, 100, 90 },
        answer,
        struct {
            fn cell(a: Answer, row: []const std.json.Value, i: usize) []const u8 {
                return switch (i) {
                    0 => text(a.get(row, "name")),
                    1 => slotType(a, row),
                    2 => orDash(text(a.get(row, "database"))),
                    3 => if (flag(a, row, "active")) "yes" else "no",
                    4 => orDash(text(a.get(row, "wal_status"))),
                    else => if (int(a.get(row, "retained_bytes"))) |b| bytes(b) else "–",
                };
            }
        }.cell,
    );
}

/// "physical", "logical, pgoutput", with "temporary" when it is.
fn slotType(a: Answer, row: []const std.json.Value) []const u8 {
    const kind = text(a.get(row, "type"));
    const plugin = text(a.get(row, "plugin"));
    const base = if (plugin.len > 0) Vapor.fmtln("{s}, {s}", .{ kind, plugin }) else kind;
    return if (flag(a, row, "temporary")) Vapor.fmtln("{s}, temporary", .{base}) else base;
}

// ── Pieces ──────────────────────────────────────────────────────────────

/// A state in a few words and what it means, open under a rule: red for
/// one to act on, faint otherwise.
fn Block(title: []const u8, body: []const u8, rule: Vapor.Types.Color) void {
    Stack()
        .width(.percent(100))
        .spacing(8)
        .padding(.{ .top = 16 })
        .border(.sharp(.{ .top = 2 }, rule))
        .children({
        Text(title).font(18, 300, .palette(.text_color)).end();
        Text(body).font(14, 300, Theme.text_muted).end();
    });
}

/// A label and a long value beside it, the value in mono.
fn Line(label: []const u8, value: []const u8) void {
    Row()
        .width(.percent(100))
        .layout(.left_center)
        .wrap(.wrap)
        .spacing(12)
        .children({
        Text(label).font(13, 300, Theme.text_muted).inlineStyle("min-width: 6em;", .{}).end();
        Text(value).fontFamily(mono).font(13, 300, .palette(.text_color)).inlineStyle("overflow-wrap: anywhere;", .{}).end();
    });
}

fn Note(message: []const u8) void {
    Row()
        .spacing(8)
        .layout(.left_center)
        .children({
        Icon(.info_circle).font(14, 400, Theme.text_muted).end();
        Text(message).font(13, 300, Theme.text_muted).end();
    });
}
