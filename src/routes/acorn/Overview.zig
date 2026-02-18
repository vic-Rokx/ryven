// Dashboard
const std = @import("std");
const Vapor = @import("vapor");
const Text = Vapor.Text;
const Box = Vapor.Box;
const Stack = Vapor.Stack;
const Center = Vapor.Center;
const Icon = Vapor.Icon;
const Label = Vapor.Label;
const TextFmt = Vapor.TextFmt;
const TextField = Vapor.TextField;
const TextArea = Vapor.TextArea;
const Animation = Vapor.Animation;
const ButtonCtx = Vapor.CtxButton;
const toggleTheme = @import("theme").toggleTheme;
const data = @import("exception_data.zig").exceptions_data;
const traces_data = @import("traces_data.zig").traces_data;
const Dashboard = @import("Dashboard.zig");
pub const Theme = Dashboard.Theme;
const Opaque = @import("../../components/Opaque.zig");
const Field = Opaque.Field;
const Tooltip = Opaque.Tooltip;
const Button = Opaque.Button;
const Chart = Opaque.Chart;
const Tabs = Opaque.Tabs;
const Table = Opaque.Table;
const Column = Opaque.Column;
const Action = Opaque.Action;
const SchemaPanel = @import("SchemaPanel.zig");
const Toast = Opaque.Toast;
const ProgressBar = Opaque.ProgressBar;

// ============================================================================
// DATA TYPES
// ============================================================================

// ============================================================================
// INITIALIZATION
// ============================================================================

var rest_chart: Chart = undefined;
const rest_requests = [_]Chart.Point{
    .{ .x = 1, .y = 10 },
    .{ .x = 2, .y = 4 },
    .{ .x = 3, .y = 0 },
    .{ .x = 4, .y = 18 },
    .{ .x = 5, .y = 12 },
    .{ .x = 6, .y = 19 },
    .{ .x = 7, .y = 24 },
    .{ .x = 8, .y = 43 },
    .{ .x = 9, .y = 25 },
    .{ .x = 10, .y = 15 },
    .{ .x = 11, .y = 29 },
    .{ .x = 12, .y = 9 },
    .{ .x = 13, .y = 9 },
    .{ .x = 14, .y = 10 },
    .{ .x = 15, .y = 30 },
    .{ .x = 16, .y = 20 },
    .{ .x = 17, .y = 35 },
    .{ .x = 18, .y = 25 },
    .{ .x = 19, .y = 10 },
    .{ .x = 20, .y = 30 },
    .{ .x = 21, .y = 35 },
    .{ .x = 22, .y = 25 },
    .{ .x = 23, .y = 30 },
};

var auth_chart: Chart = undefined;
const auth_requests = [_]Chart.Point{
    .{ .x = 1, .y = 30 },
    .{ .x = 2, .y = 24 },
    .{ .x = 3, .y = 10 },
    .{ .x = 4, .y = 0 },
    .{ .x = 5, .y = 12 },
    .{ .x = 6, .y = 24 },
    .{ .x = 7, .y = 20 },
    .{ .x = 8, .y = 100 },
    .{ .x = 9, .y = 80 },
    .{ .x = 10, .y = 74 },
    .{ .x = 11, .y = 32 },
    .{ .x = 12, .y = 18 },
    .{ .x = 13, .y = 1 },
    .{ .x = 14, .y = 20 },
    .{ .x = 15, .y = 10 },
    .{ .x = 16, .y = 20 },
    .{ .x = 17, .y = 25 },
    .{ .x = 18, .y = 25 },
    .{ .x = 19, .y = 20 },
    .{ .x = 20, .y = 40 },
    .{ .x = 21, .y = 15 },
    .{ .x = 22, .y = 45 },
    .{ .x = 23, .y = 20 },
};

var storage_chart: Chart = undefined;
const storage_requests = [_]Chart.Point{
    .{ .x = 1, .y = 30 },
    .{ .x = 2, .y = 24 },
    .{ .x = 3, .y = 10 },
    .{ .x = 4, .y = 0 },
    .{ .x = 5, .y = 12 },
    .{ .x = 6, .y = 24 },
    .{ .x = 7, .y = 20 },
    .{ .x = 8, .y = 100 },
    .{ .x = 9, .y = 80 },
    .{ .x = 10, .y = 74 },
    .{ .x = 11, .y = 32 },
    .{ .x = 12, .y = 18 },
    .{ .x = 13, .y = 1 },
    .{ .x = 14, .y = 20 },
    .{ .x = 15, .y = 10 },
    .{ .x = 16, .y = 20 },
    .{ .x = 17, .y = 25 },
    .{ .x = 18, .y = 25 },
    .{ .x = 19, .y = 20 },
    .{ .x = 20, .y = 40 },
    .{ .x = 21, .y = 15 },
    .{ .x = 22, .y = 45 },
    .{ .x = 23, .y = 20 },
};

var error_chart: Chart = undefined;
const error_requests = [_]Chart.Point{
    .{ .x = 1, .y = 30 },
    .{ .x = 2, .y = 24 },
    .{ .x = 3, .y = 10 },
    .{ .x = 4, .y = 0 },
    .{ .x = 5, .y = 12 },
    .{ .x = 6, .y = 24 },
    .{ .x = 7, .y = 20 },
    .{ .x = 8, .y = 100 },
    .{ .x = 9, .y = 80 },
    .{ .x = 10, .y = 74 },
    .{ .x = 11, .y = 32 },
    .{ .x = 12, .y = 18 },
    .{ .x = 13, .y = 1 },
    .{ .x = 14, .y = 20 },
    .{ .x = 15, .y = 10 },
    .{ .x = 16, .y = 20 },
    .{ .x = 17, .y = 25 },
    .{ .x = 18, .y = 25 },
    .{ .x = 19, .y = 20 },
    .{ .x = 20, .y = 40 },
    .{ .x = 21, .y = 15 },
    .{ .x = 22, .y = 45 },
    .{ .x = 23, .y = 20 },
};

const put_color = Vapor.Types.Color.hex("#f59e0b");
const delete_color = Vapor.Types.Color.hex("#f59e0b");
const head_color = Vapor.Types.Color.hex("#f59e0b");
const options_color = Vapor.Types.Color.hex("#f59e0b");

const get_color = Vapor.Types.Color.hex("#222160");
const post_color = Vapor.Types.Color.hex("#3344FF");
const patch_color = Vapor.Types.Color.hex("#6C757D");

var http_chart: Chart = undefined;
var response_times_chart: Chart = undefined;
var bandwidth_chart: Chart = undefined;
var latency_chart: Chart = undefined;
var middleware_chart: Chart = undefined;
var fast_data_transfer_chart: Chart = undefined;
var memory_chart: Chart = undefined;

const http_requests = [_]Chart.Point{
    Chart.Point{ .x = 1, .stack = &.{ .{ .value = 52, .color = get_color }, .{ .value = 11, .color = post_color }, .{ .value = 9, .color = patch_color } } },
    Chart.Point{ .x = 2, .stack = &.{ .{ .value = 48, .color = get_color }, .{ .value = 13, .color = post_color }, .{ .value = 10, .color = patch_color } } },
    Chart.Point{ .x = 3, .stack = &.{ .{ .value = 55, .color = get_color }, .{ .value = 12, .color = post_color }, .{ .value = 11, .color = patch_color } } },
    Chart.Point{ .x = 4, .stack = &.{ .{ .value = 20, .color = get_color }, .{ .value = 14, .color = post_color }, .{ .value = 12, .color = patch_color } } },
    Chart.Point{ .x = 5, .stack = &.{ .{ .value = 48, .color = get_color }, .{ .value = 13, .color = post_color }, .{ .value = 12, .color = patch_color } } },
    Chart.Point{ .x = 6, .stack = &.{ .{ .value = 62, .color = get_color }, .{ .value = 15, .color = post_color }, .{ .value = 13, .color = patch_color } } },
    Chart.Point{ .x = 7, .stack = &.{ .{ .value = 85, .color = get_color }, .{ .value = 16, .color = post_color }, .{ .value = 14, .color = patch_color } } },
    Chart.Point{ .x = 8, .stack = &.{ .{ .value = 83, .color = get_color }, .{ .value = 15, .color = post_color }, .{ .value = 13, .color = patch_color } } },
    Chart.Point{ .x = 9, .stack = &.{ .{ .value = 31, .color = get_color }, .{ .value = 14, .color = post_color }, .{ .value = 12, .color = patch_color } } },
    Chart.Point{ .x = 10, .stack = &.{ .{ .value = 49, .color = get_color }, .{ .value = 13, .color = post_color }, .{ .value = 11, .color = patch_color } } },

    Chart.Point{ .x = 11, .stack = &.{ .{ .value = 44, .color = get_color }, .{ .value = 15, .color = post_color }, .{ .value = 13, .color = patch_color } } },
    Chart.Point{ .x = 12, .stack = &.{ .{ .value = 36, .color = get_color }, .{ .value = 16, .color = post_color }, .{ .value = 14, .color = patch_color } } },
    Chart.Point{ .x = 13, .stack = &.{ .{ .value = 88, .color = get_color }, .{ .value = 17, .color = post_color }, .{ .value = 15, .color = patch_color } } },
    Chart.Point{ .x = 14, .stack = &.{ .{ .value = 20, .color = get_color }, .{ .value = 18, .color = post_color }, .{ .value = 16, .color = patch_color } } },
    Chart.Point{ .x = 15, .stack = &.{ .{ .value = 72, .color = get_color }, .{ .value = 19, .color = post_color }, .{ .value = 17, .color = patch_color } } },

    Chart.Point{ .x = 16, .stack = &.{ .{ .value = 61, .color = get_color }, .{ .value = 18, .color = post_color }, .{ .value = 16, .color = patch_color } } },
    Chart.Point{ .x = 17, .stack = &.{ .{ .value = 19, .color = get_color }, .{ .value = 17, .color = post_color }, .{ .value = 15, .color = patch_color } } },
    Chart.Point{ .x = 18, .stack = &.{ .{ .value = 37, .color = get_color }, .{ .value = 16, .color = post_color }, .{ .value = 14, .color = patch_color } } },
    Chart.Point{ .x = 19, .stack = &.{ .{ .value = 65, .color = get_color }, .{ .value = 15, .color = post_color }, .{ .value = 13, .color = patch_color } } },
    Chart.Point{ .x = 20, .stack = &.{ .{ .value = 93, .color = get_color }, .{ .value = 14, .color = post_color }, .{ .value = 12, .color = patch_color } } },

    Chart.Point{ .x = 21, .stack = &.{ .{ .value = 36, .color = get_color }, .{ .value = 15, .color = post_color }, .{ .value = 13, .color = patch_color } } },
    Chart.Point{ .x = 22, .stack = &.{ .{ .value = 88, .color = get_color }, .{ .value = 16, .color = post_color }, .{ .value = 14, .color = patch_color } } },
    Chart.Point{ .x = 23, .stack = &.{ .{ .value = 90, .color = get_color }, .{ .value = 17, .color = post_color }, .{ .value = 15, .color = patch_color } } },
    Chart.Point{ .x = 24, .stack = &.{ .{ .value = 92, .color = get_color }, .{ .value = 18, .color = post_color }, .{ .value = 16, .color = patch_color } } },
    Chart.Point{ .x = 25, .stack = &.{ .{ .value = 24, .color = get_color }, .{ .value = 19, .color = post_color }, .{ .value = 17, .color = patch_color } } },

    Chart.Point{ .x = 26, .stack = &.{ .{ .value = 93, .color = get_color }, .{ .value = 18, .color = post_color }, .{ .value = 16, .color = patch_color } } },
    Chart.Point{ .x = 27, .stack = &.{ .{ .value = 51, .color = get_color }, .{ .value = 17, .color = post_color }, .{ .value = 15, .color = patch_color } } },
    Chart.Point{ .x = 28, .stack = &.{ .{ .value = 49, .color = get_color }, .{ .value = 16, .color = post_color }, .{ .value = 14, .color = patch_color } } },
    Chart.Point{ .x = 29, .stack = &.{ .{ .value = 77, .color = get_color }, .{ .value = 15, .color = post_color }, .{ .value = 13, .color = patch_color } } },
    Chart.Point{ .x = 30, .stack = &.{ .{ .value = 65, .color = get_color }, .{ .value = 14, .color = post_color }, .{ .value = 12, .color = patch_color } } },

    Chart.Point{ .x = 31, .stack = &.{ .{ .value = 68, .color = get_color }, .{ .value = 15, .color = post_color }, .{ .value = 13, .color = patch_color } } },
    Chart.Point{ .x = 32, .stack = &.{ .{ .value = 70, .color = get_color }, .{ .value = 16, .color = post_color }, .{ .value = 14, .color = patch_color } } },
    Chart.Point{ .x = 33, .stack = &.{ .{ .value = 72, .color = get_color }, .{ .value = 17, .color = post_color }, .{ .value = 15, .color = patch_color } } },
    Chart.Point{ .x = 34, .stack = &.{ .{ .value = 74, .color = get_color }, .{ .value = 18, .color = post_color }, .{ .value = 16, .color = patch_color } } },
    Chart.Point{ .x = 35, .stack = &.{ .{ .value = 76, .color = get_color }, .{ .value = 19, .color = post_color }, .{ .value = 17, .color = patch_color } } },

    Chart.Point{ .x = 36, .stack = &.{ .{ .value = 95, .color = get_color }, .{ .value = 18, .color = post_color }, .{ .value = 16, .color = patch_color } } },
    Chart.Point{ .x = 37, .stack = &.{ .{ .value = 93, .color = get_color }, .{ .value = 17, .color = post_color }, .{ .value = 15, .color = patch_color } } },
    Chart.Point{ .x = 38, .stack = &.{ .{ .value = 41, .color = get_color }, .{ .value = 16, .color = post_color }, .{ .value = 14, .color = patch_color } } },
    Chart.Point{ .x = 39, .stack = &.{ .{ .value = 39, .color = get_color }, .{ .value = 15, .color = post_color }, .{ .value = 13, .color = patch_color } } },
    Chart.Point{ .x = 40, .stack = &.{ .{ .value = 67, .color = get_color }, .{ .value = 14, .color = post_color }, .{ .value = 12, .color = patch_color } } },

    Chart.Point{ .x = 41, .stack = &.{ .{ .value = 40, .color = get_color }, .{ .value = 15, .color = post_color }, .{ .value = 13, .color = patch_color } } },
    Chart.Point{ .x = 42, .stack = &.{ .{ .value = 82, .color = get_color }, .{ .value = 16, .color = post_color }, .{ .value = 14, .color = patch_color } } },
    Chart.Point{ .x = 43, .stack = &.{ .{ .value = 34, .color = get_color }, .{ .value = 17, .color = post_color }, .{ .value = 15, .color = patch_color } } },
    Chart.Point{ .x = 44, .stack = &.{ .{ .value = 46, .color = get_color }, .{ .value = 18, .color = post_color }, .{ .value = 16, .color = patch_color } } },
    Chart.Point{ .x = 45, .stack = &.{ .{ .value = 28, .color = get_color }, .{ .value = 19, .color = post_color }, .{ .value = 17, .color = patch_color } } },

    Chart.Point{ .x = 46, .stack = &.{ .{ .value = 77, .color = get_color }, .{ .value = 18, .color = post_color }, .{ .value = 16, .color = patch_color } } },
    Chart.Point{ .x = 47, .stack = &.{ .{ .value = 85, .color = get_color }, .{ .value = 17, .color = post_color }, .{ .value = 15, .color = patch_color } } },
    Chart.Point{ .x = 48, .stack = &.{ .{ .value = 63, .color = get_color }, .{ .value = 16, .color = post_color }, .{ .value = 14, .color = patch_color } } },
    Chart.Point{ .x = 49, .stack = &.{ .{ .value = 91, .color = get_color }, .{ .value = 15, .color = post_color }, .{ .value = 13, .color = patch_color } } },
    Chart.Point{ .x = 50, .stack = &.{ .{ .value = 29, .color = get_color }, .{ .value = 14, .color = post_color }, .{ .value = 12, .color = patch_color } } },
};

const api_color = Vapor.Types.Color.hex("#595959"); // green
const auth_color = Vapor.Types.Color.hex("#787878"); // blue
const db_color = Vapor.Types.Color.hex("#939393"); // amber
const cache_color = Vapor.Types.Color.hex("#C4C4C4"); // purple
const worker_color = Vapor.Types.Color.hex("#EECC42"); // red

// zig fmt: off
const api_response_time = [_]Chart.Point{
    // Night hours - low traffic, stable ~30-50ms
    .{ .x=1, .y=34 }, .{ .x=2, .y=31 }, .{ .x=3, .y=33 }, .{ .x=4, .y=29 }, .{ .x=5, .y=32 },
    .{ .x=6, .y=30 }, .{ .x=7, .y=35 }, .{ .x=8, .y=31 }, .{ .x=9, .y=28 }, .{ .x=10, .y=33 },
    .{ .x=11, .y=36 }, .{ .x=12, .y=32 }, .{ .x=13, .y=30 }, .{ .x=14, .y=34 }, .{ .x=15, .y=31 },
    .{ .x=16, .y=29 }, .{ .x=17, .y=33 }, .{ .x=18, .y=35 }, .{ .x=19, .y=32 }, .{ .x=20, .y=30 },
    // Morning ramp-up ~40-65ms
    .{ .x=21, .y=38 }, .{ .x=22, .y=42 }, .{ .x=23, .y=45 }, .{ .x=24, .y=48 }, .{ .x=25, .y=52 },
    .{ .x=26, .y=55 }, .{ .x=27, .y=51 }, .{ .x=28, .y=58 }, .{ .x=29, .y=54 }, .{ .x=30, .y=61 },
    .{ .x=31, .y=57 }, .{ .x=32, .y=63 }, .{ .x=33, .y=59 }, .{ .x=34, .y=65 }, .{ .x=35, .y=62 },
    .{ .x=36, .y=68 }, .{ .x=37, .y=64 }, .{ .x=38, .y=71 }, .{ .x=39, .y=66 }, .{ .x=40, .y=69 },
    // Peak hours - higher baseline ~60-90ms with a spike (deploy/incident)
    .{ .x=41, .y=72 }, .{ .x=42, .y=75 }, .{ .x=43, .y=78 }, .{ .x=44, .y=74 }, .{ .x=45, .y=82 },
    .{ .x=46, .y=79 }, .{ .x=47, .y=85 }, .{ .x=48, .y=81 }, .{ .x=49, .y=77 }, .{ .x=50, .y=83 },
    .{ .x=51, .y=86 }, .{ .x=52, .y=342 }, // <-- upstream timeout spike
    .{ .x=53, .y=289 }, .{ .x=54, .y=124 }, .{ .x=55, .y=91 }, // recovery
    .{ .x=56, .y=84 }, .{ .x=57, .y=80 }, .{ .x=58, .y=78 }, .{ .x=59, .y=82 }, .{ .x=60, .y=76 },
    // Sustained peak ~70-95ms
    .{ .x=61, .y=79 }, .{ .x=62, .y=85 }, .{ .x=63, .y=88 }, .{ .x=64, .y=83 }, .{ .x=65, .y=91 },
    .{ .x=66, .y=87 }, .{ .x=67, .y=93 }, .{ .x=68, .y=89 }, .{ .x=69, .y=86 }, .{ .x=70, .y=92 },
    .{ .x=71, .y=88 }, .{ .x=72, .y=84 }, .{ .x=73, .y=90 }, .{ .x=74, .y=95 }, .{ .x=75, .y=91 },
    .{ .x=76, .y=87 }, .{ .x=77, .y=93 }, .{ .x=78, .y=89 }, .{ .x=79, .y=85 }, .{ .x=80, .y=82 },
    // Afternoon - slight dip ~65-85ms, minor GC pause
    .{ .x=81, .y=78 }, .{ .x=82, .y=74 }, .{ .x=83, .y=71 }, .{ .x=84, .y=76 }, .{ .x=85, .y=73 },
    .{ .x=86, .y=69 }, .{ .x=87, .y=148 }, // <-- GC pause or cold start
    .{ .x=88, .y=82 }, .{ .x=89, .y=72 }, .{ .x=90, .y=68 },
    .{ .x=91, .y=74 }, .{ .x=92, .y=70 }, .{ .x=93, .y=66 }, .{ .x=94, .y=72 }, .{ .x=95, .y=68 },
    .{ .x=96, .y=75 }, .{ .x=97, .y=71 }, .{ .x=98, .y=67 }, .{ .x=99, .y=73 }, .{ .x=100, .y=69 },
    // Second peak / evening burst ~70-90ms
    .{ .x=101, .y=74 }, .{ .x=102, .y=78 }, .{ .x=103, .y=82 }, .{ .x=104, .y=86 }, .{ .x=105, .y=83 },
    .{ .x=106, .y=88 }, .{ .x=107, .y=91 }, .{ .x=108, .y=87 }, .{ .x=109, .y=84 }, .{ .x=110, .y=89 },
    .{ .x=111, .y=92 }, .{ .x=112, .y=88 }, .{ .x=113, .y=85 }, .{ .x=114, .y=81 }, .{ .x=115, .y=78 },
    .{ .x=116, .y=83 }, .{ .x=117, .y=79 }, .{ .x=118, .y=76 }, .{ .x=119, .y=82 }, .{ .x=120, .y=78 },
    // Evening wind-down ~55-75ms
    .{ .x=121, .y=74 }, .{ .x=122, .y=70 }, .{ .x=123, .y=67 }, .{ .x=124, .y=63 }, .{ .x=125, .y=66 },
    .{ .x=126, .y=62 }, .{ .x=127, .y=59 }, .{ .x=128, .y=64 }, .{ .x=129, .y=61 }, .{ .x=130, .y=57 },
    .{ .x=131, .y=63 }, .{ .x=132, .y=60 }, .{ .x=133, .y=56 }, .{ .x=134, .y=59 }, .{ .x=135, .y=55 },
    .{ .x=136, .y=52 }, .{ .x=137, .y=58 }, .{ .x=138, .y=54 }, .{ .x=139, .y=51 }, .{ .x=140, .y=57 },
    // Late evening ~40-55ms
    .{ .x=141, .y=53 }, .{ .x=142, .y=49 }, .{ .x=143, .y=46 }, .{ .x=144, .y=50 }, .{ .x=145, .y=47 },
    .{ .x=146, .y=44 }, .{ .x=147, .y=48 }, .{ .x=148, .y=45 }, .{ .x=149, .y=42 }, .{ .x=150, .y=46 },
    .{ .x=151, .y=43 }, .{ .x=152, .y=47 }, .{ .x=153, .y=44 }, .{ .x=154, .y=41 }, .{ .x=155, .y=45 },
    .{ .x=156, .y=42 }, .{ .x=157, .y=39 }, .{ .x=158, .y=43 }, .{ .x=159, .y=40 }, .{ .x=160, .y=37 },
    // Night again ~28-40ms, one more small blip
    .{ .x=161, .y=36 }, .{ .x=162, .y=34 }, .{ .x=163, .y=38 }, .{ .x=164, .y=35 }, .{ .x=165, .y=32 },
    .{ .x=166, .y=36 }, .{ .x=167, .y=33 }, .{ .x=168, .y=30 }, .{ .x=169, .y=34 }, .{ .x=170, .y=31 },
    .{ .x=171, .y=28 }, .{ .x=172, .y=32 }, .{ .x=173, .y=29 }, .{ .x=174, .y=105 }, // <-- cron job / batch process
    .{ .x=175, .y=68 }, .{ .x=176, .y=38 },
    .{ .x=177, .y=33 }, .{ .x=178, .y=30 }, .{ .x=179, .y=34 }, .{ .x=180, .y=31 },
    .{ .x=181, .y=28 }, .{ .x=182, .y=32 }, .{ .x=183, .y=29 }, .{ .x=184, .y=27 }, .{ .x=185, .y=31 },
    .{ .x=186, .y=33 }, .{ .x=187, .y=30 }, .{ .x=188, .y=28 }, .{ .x=189, .y=32 }, .{ .x=190, .y=29 },
    .{ .x=191, .y=27 }, .{ .x=192, .y=31 }, .{ .x=193, .y=34 }, .{ .x=194, .y=30 }, .{ .x=195, .y=28 },
    .{ .x=196, .y=33 }, .{ .x=197, .y=31 }, .{ .x=198, .y=29 }, .{ .x=199, .y=27 }, .{ .x=200, .y=30 },
};

// Auth - higher baseline (~80-140ms) due to crypto/token ops, occasional token refresh spikes,
// JWT validation cache misses, and OIDC provider latency bursts
const auth_response_time = [_]Chart.Point{
    // Night - low auth traffic, stable ~82-95ms
    .{ .x=1, .y=85 }, .{ .x=2, .y=88 }, .{ .x=3, .y=83 }, .{ .x=4, .y=87 }, .{ .x=5, .y=84 },
    .{ .x=6, .y=89 }, .{ .x=7, .y=86 }, .{ .x=8, .y=82 }, .{ .x=9, .y=91 }, .{ .x=10, .y=85 },
    .{ .x=11, .y=88 }, .{ .x=12, .y=84 }, .{ .x=13, .y=90 }, .{ .x=14, .y=86 }, .{ .x=15, .y=83 },
    .{ .x=16, .y=87 }, .{ .x=17, .y=92 }, .{ .x=18, .y=85 }, .{ .x=19, .y=89 }, .{ .x=20, .y=84 },
    // Morning login surge ~95-125ms
    .{ .x=21, .y=93 }, .{ .x=22, .y=98 }, .{ .x=23, .y=104 }, .{ .x=24, .y=108 }, .{ .x=25, .y=112 },
    .{ .x=26, .y=118 }, .{ .x=27, .y=115 }, .{ .x=28, .y=122 }, .{ .x=29, .y=119 }, .{ .x=30, .y=125 },
    .{ .x=31, .y=121 }, .{ .x=32, .y=117 }, .{ .x=33, .y=124 }, .{ .x=34, .y=120 }, .{ .x=35, .y=116 },
    .{ .x=36, .y=123 }, .{ .x=37, .y=119 }, .{ .x=38, .y=126 }, .{ .x=39, .y=122 }, .{ .x=40, .y=118 },
    // Peak - OIDC provider slowdown spike
    .{ .x=41, .y=124 }, .{ .x=42, .y=128 }, .{ .x=43, .y=131 }, .{ .x=44, .y=127 }, .{ .x=45, .y=134 },
    .{ .x=46, .y=130 }, .{ .x=47, .y=136 }, .{ .x=48, .y=132 },
    .{ .x=49, .y=487 }, .{ .x=50, .y=523 }, // <-- OIDC provider timeout
    .{ .x=51, .y=312 }, .{ .x=52, .y=178 }, .{ .x=53, .y=141 }, // recovery
    .{ .x=54, .y=133 }, .{ .x=55, .y=129 },
    .{ .x=56, .y=135 }, .{ .x=57, .y=131 }, .{ .x=58, .y=128 }, .{ .x=59, .y=133 }, .{ .x=60, .y=137 },
    // Sustained peak with token refresh churn ~120-140ms
    .{ .x=61, .y=132 }, .{ .x=62, .y=138 }, .{ .x=63, .y=134 }, .{ .x=64, .y=129 }, .{ .x=65, .y=136 },
    .{ .x=66, .y=141 }, .{ .x=67, .y=137 }, .{ .x=68, .y=133 }, .{ .x=69, .y=139 }, .{ .x=70, .y=135 },
    .{ .x=71, .y=130 }, .{ .x=72, .y=126 }, .{ .x=73, .y=132 }, .{ .x=74, .y=138 }, .{ .x=75, .y=134 },
    .{ .x=76, .y=129 }, .{ .x=77, .y=135 }, .{ .x=78, .y=131 }, .{ .x=79, .y=127 }, .{ .x=80, .y=133 },
    // Afternoon dip ~105-125ms, JWT cache miss blip
    .{ .x=81, .y=128 }, .{ .x=82, .y=123 }, .{ .x=83, .y=119 }, .{ .x=84, .y=115 }, .{ .x=85, .y=121 },
    .{ .x=86, .y=117 }, .{ .x=87, .y=113 }, .{ .x=88, .y=109 },
    .{ .x=89, .y=215 }, // <-- JWT signing key rotation
    .{ .x=90, .y=156 }, .{ .x=91, .y=118 },
    .{ .x=92, .y=112 }, .{ .x=93, .y=108 }, .{ .x=94, .y=114 }, .{ .x=95, .y=110 },
    .{ .x=96, .y=106 }, .{ .x=97, .y=112 }, .{ .x=98, .y=108 }, .{ .x=99, .y=104 }, .{ .x=100, .y=110 },
    // Evening second wave ~110-130ms
    .{ .x=101, .y=113 }, .{ .x=102, .y=118 }, .{ .x=103, .y=122 }, .{ .x=104, .y=126 }, .{ .x=105, .y=121 },
    .{ .x=106, .y=128 }, .{ .x=107, .y=124 }, .{ .x=108, .y=130 }, .{ .x=109, .y=126 }, .{ .x=110, .y=122 },
    .{ .x=111, .y=128 }, .{ .x=112, .y=132 }, .{ .x=113, .y=127 }, .{ .x=114, .y=123 }, .{ .x=115, .y=119 },
    .{ .x=116, .y=125 }, .{ .x=117, .y=121 }, .{ .x=118, .y=117 }, .{ .x=119, .y=123 }, .{ .x=120, .y=119 },
    // Wind-down ~95-115ms
    .{ .x=121, .y=115 }, .{ .x=122, .y=111 }, .{ .x=123, .y=107 }, .{ .x=124, .y=112 }, .{ .x=125, .y=108 },
    .{ .x=126, .y=104 }, .{ .x=127, .y=100 }, .{ .x=128, .y=106 }, .{ .x=129, .y=102 }, .{ .x=130, .y=98 },
    .{ .x=131, .y=103 }, .{ .x=132, .y=99 }, .{ .x=133, .y=95 }, .{ .x=134, .y=101 }, .{ .x=135, .y=97 },
    .{ .x=136, .y=93 }, .{ .x=137, .y=99 }, .{ .x=138, .y=95 }, .{ .x=139, .y=91 }, .{ .x=140, .y=97 },
    // Late evening ~85-100ms
    .{ .x=141, .y=94 }, .{ .x=142, .y=90 }, .{ .x=143, .y=96 }, .{ .x=144, .y=92 }, .{ .x=145, .y=88 },
    .{ .x=146, .y=93 }, .{ .x=147, .y=89 }, .{ .x=148, .y=85 }, .{ .x=149, .y=91 }, .{ .x=150, .y=87 },
    .{ .x=151, .y=92 }, .{ .x=152, .y=88 }, .{ .x=153, .y=84 }, .{ .x=154, .y=90 }, .{ .x=155, .y=86 },
    .{ .x=156, .y=82 }, .{ .x=157, .y=88 }, .{ .x=158, .y=84 }, .{ .x=159, .y=90 }, .{ .x=160, .y=86 },
    // Night again ~80-92ms
    .{ .x=161, .y=84 }, .{ .x=162, .y=88 }, .{ .x=163, .y=82 }, .{ .x=164, .y=86 }, .{ .x=165, .y=90 },
    .{ .x=166, .y=84 }, .{ .x=167, .y=81 }, .{ .x=168, .y=87 }, .{ .x=169, .y=83 }, .{ .x=170, .y=89 },
    .{ .x=171, .y=85 }, .{ .x=172, .y=82 }, .{ .x=173, .y=88 }, .{ .x=174, .y=84 }, .{ .x=175, .y=80 },
    .{ .x=176, .y=86 }, .{ .x=177, .y=83 }, .{ .x=178, .y=89 }, .{ .x=179, .y=85 }, .{ .x=180, .y=81 },
    .{ .x=181, .y=87 }, .{ .x=182, .y=83 }, .{ .x=183, .y=86 }, .{ .x=184, .y=82 }, .{ .x=185, .y=88 },
    .{ .x=186, .y=84 }, .{ .x=187, .y=80 }, .{ .x=188, .y=86 }, .{ .x=189, .y=83 }, .{ .x=190, .y=87 },
    .{ .x=191, .y=84 }, .{ .x=192, .y=81 }, .{ .x=193, .y=85 }, .{ .x=194, .y=89 }, .{ .x=195, .y=83 },
    .{ .x=196, .y=86 }, .{ .x=197, .y=82 }, .{ .x=198, .y=88 }, .{ .x=199, .y=85 }, .{ .x=200, .y=83 },
};

// DB - baseline ~8-25ms for indexed queries, occasional slow query spikes from
// table scans, connection pool exhaustion, or vacuum operations
const db_response_time = [_]Chart.Point{
    // Night - minimal load, fast queries ~8-14ms
    .{ .x=1, .y=9 }, .{ .x=2, .y=11 }, .{ .x=3, .y=8 }, .{ .x=4, .y=12 }, .{ .x=5, .y=10 },
    .{ .x=6, .y=9 }, .{ .x=7, .y=13 }, .{ .x=8, .y=11 }, .{ .x=9, .y=8 }, .{ .x=10, .y=10 },
    .{ .x=11, .y=12 }, .{ .x=12, .y=9 }, .{ .x=13, .y=11 }, .{ .x=14, .y=14 }, .{ .x=15, .y=10 },
    .{ .x=16, .y=8 }, .{ .x=17, .y=12 }, .{ .x=18, .y=9 },
    .{ .x=19, .y=67 }, // <-- autovacuum kicked in
    .{ .x=20, .y=14 },
    // Morning ramp ~12-22ms
    .{ .x=21, .y=13 }, .{ .x=22, .y=15 }, .{ .x=23, .y=14 }, .{ .x=24, .y=17 }, .{ .x=25, .y=16 },
    .{ .x=26, .y=19 }, .{ .x=27, .y=18 }, .{ .x=28, .y=15 }, .{ .x=29, .y=20 }, .{ .x=30, .y=17 },
    .{ .x=31, .y=21 }, .{ .x=32, .y=19 }, .{ .x=33, .y=16 }, .{ .x=34, .y=22 }, .{ .x=35, .y=18 },
    .{ .x=36, .y=20 }, .{ .x=37, .y=23 }, .{ .x=38, .y=19 }, .{ .x=39, .y=17 }, .{ .x=40, .y=21 },
    // Peak hours ~18-30ms, with a bad query spike
    .{ .x=41, .y=23 }, .{ .x=42, .y=25 }, .{ .x=43, .y=22 }, .{ .x=44, .y=27 }, .{ .x=45, .y=24 },
    .{ .x=46, .y=29 }, .{ .x=47, .y=26 }, .{ .x=48, .y=23 }, .{ .x=49, .y=28 }, .{ .x=50, .y=25 },
    .{ .x=51, .y=30 }, .{ .x=52, .y=27 },
    .{ .x=53, .y=184 }, .{ .x=54, .y=247 }, // <-- missing index / full table scan
    .{ .x=55, .y=156 }, .{ .x=56, .y=68 }, .{ .x=57, .y=34 }, // recovery after query kill
    .{ .x=58, .y=28 }, .{ .x=59, .y=25 }, .{ .x=60, .y=29 },
    // Sustained peak ~20-32ms
    .{ .x=61, .y=26 }, .{ .x=62, .y=31 }, .{ .x=63, .y=28 }, .{ .x=64, .y=24 }, .{ .x=65, .y=30 },
    .{ .x=66, .y=27 }, .{ .x=67, .y=33 }, .{ .x=68, .y=29 }, .{ .x=69, .y=25 }, .{ .x=70, .y=31 },
    .{ .x=71, .y=28 }, .{ .x=72, .y=24 }, .{ .x=73, .y=30 }, .{ .x=74, .y=26 }, .{ .x=75, .y=32 },
    .{ .x=76, .y=29 }, .{ .x=77, .y=25 }, .{ .x=78, .y=31 }, .{ .x=79, .y=27 }, .{ .x=80, .y=23 },
    // Afternoon ~16-26ms, connection pool blip
    .{ .x=81, .y=22 }, .{ .x=82, .y=19 }, .{ .x=83, .y=24 }, .{ .x=84, .y=21 }, .{ .x=85, .y=18 },
    .{ .x=86, .y=23 }, .{ .x=87, .y=20 },
    .{ .x=88, .y=112 }, // <-- connection pool exhaustion
    .{ .x=89, .y=45 }, .{ .x=90, .y=22 },
    .{ .x=91, .y=19 }, .{ .x=92, .y=25 }, .{ .x=93, .y=21 }, .{ .x=94, .y=17 }, .{ .x=95, .y=23 },
    .{ .x=96, .y=20 }, .{ .x=97, .y=16 }, .{ .x=98, .y=22 }, .{ .x=99, .y=18 }, .{ .x=100, .y=24 },
    // Evening ~15-25ms
    .{ .x=101, .y=20 }, .{ .x=102, .y=23 }, .{ .x=103, .y=19 }, .{ .x=104, .y=26 }, .{ .x=105, .y=22 },
    .{ .x=106, .y=18 }, .{ .x=107, .y=24 }, .{ .x=108, .y=21 }, .{ .x=109, .y=17 }, .{ .x=110, .y=23 },
    .{ .x=111, .y=20 }, .{ .x=112, .y=26 }, .{ .x=113, .y=22 }, .{ .x=114, .y=19 }, .{ .x=115, .y=25 },
    .{ .x=116, .y=21 }, .{ .x=117, .y=17 }, .{ .x=118, .y=23 }, .{ .x=119, .y=20 }, .{ .x=120, .y=16 },
    // Wind-down ~10-20ms
    .{ .x=121, .y=18 }, .{ .x=122, .y=15 }, .{ .x=123, .y=21 }, .{ .x=124, .y=17 }, .{ .x=125, .y=13 },
    .{ .x=126, .y=19 }, .{ .x=127, .y=16 }, .{ .x=128, .y=12 }, .{ .x=129, .y=18 }, .{ .x=130, .y=14 },
    .{ .x=131, .y=11 }, .{ .x=132, .y=17 }, .{ .x=133, .y=13 }, .{ .x=134, .y=16 }, .{ .x=135, .y=12 },
    .{ .x=136, .y=15 }, .{ .x=137, .y=11 }, .{ .x=138, .y=14 }, .{ .x=139, .y=18 }, .{ .x=140, .y=13 },
    // Late evening ~8-15ms
    .{ .x=141, .y=12 }, .{ .x=142, .y=10 }, .{ .x=143, .y=14 }, .{ .x=144, .y=11 }, .{ .x=145, .y=9 },
    .{ .x=146, .y=13 }, .{ .x=147, .y=10 }, .{ .x=148, .y=8 }, .{ .x=149, .y=12 }, .{ .x=150, .y=11 },
    .{ .x=151, .y=9 }, .{ .x=152, .y=14 }, .{ .x=153, .y=10 }, .{ .x=154, .y=8 }, .{ .x=155, .y=12 },
    .{ .x=156, .y=11 }, .{ .x=157, .y=9 }, .{ .x=158, .y=13 }, .{ .x=159, .y=10 }, .{ .x=160, .y=8 },
    // Night ~7-13ms
    .{ .x=161, .y=10 }, .{ .x=162, .y=8 }, .{ .x=163, .y=12 }, .{ .x=164, .y=9 }, .{ .x=165, .y=11 },
    .{ .x=166, .y=8 }, .{ .x=167, .y=13 }, .{ .x=168, .y=10 }, .{ .x=169, .y=7 }, .{ .x=170, .y=11 },
    .{ .x=171, .y=9 }, .{ .x=172, .y=12 }, .{ .x=173, .y=8 }, .{ .x=174, .y=10 }, .{ .x=175, .y=13 },
    .{ .x=176, .y=9 }, .{ .x=177, .y=7 }, .{ .x=178, .y=11 }, .{ .x=179, .y=8 }, .{ .x=180, .y=10 },
    .{ .x=181, .y=12 }, .{ .x=182, .y=9 }, .{ .x=183, .y=7 }, .{ .x=184, .y=11 }, .{ .x=185, .y=8 },
    .{ .x=186, .y=10 }, .{ .x=187, .y=13 }, .{ .x=188, .y=9 }, .{ .x=189, .y=7 }, .{ .x=190, .y=11 },
    .{ .x=191, .y=8 }, .{ .x=192, .y=10 }, .{ .x=193, .y=12 }, .{ .x=194, .y=9 }, .{ .x=195, .y=7 },
    .{ .x=196, .y=11 }, .{ .x=197, .y=8 }, .{ .x=198, .y=10 }, .{ .x=199, .y=9 }, .{ .x=200, .y=11 },
};

// Cache (Redis/memcached) - very fast baseline ~1-5ms, extremely consistent,
// rare spikes from evictions, reconnects, or serialization of large objects
const cache_response_time = [_]Chart.Point{
    // Night ~1-3ms, ultra stable
    .{ .x=1, .y=2 }, .{ .x=2, .y=1 }, .{ .x=3, .y=2 }, .{ .x=4, .y=3 }, .{ .x=5, .y=1 },
    .{ .x=6, .y=2 }, .{ .x=7, .y=2 }, .{ .x=8, .y=1 }, .{ .x=9, .y=3 }, .{ .x=10, .y=2 },
    .{ .x=11, .y=1 }, .{ .x=12, .y=2 }, .{ .x=13, .y=1 }, .{ .x=14, .y=3 }, .{ .x=15, .y=2 },
    .{ .x=16, .y=1 }, .{ .x=17, .y=2 }, .{ .x=18, .y=3 }, .{ .x=19, .y=1 }, .{ .x=20, .y=2 },
    // Morning ~2-4ms
    .{ .x=21, .y=2 }, .{ .x=22, .y=3 }, .{ .x=23, .y=2 }, .{ .x=24, .y=4 }, .{ .x=25, .y=3 },
    .{ .x=26, .y=2 }, .{ .x=27, .y=3 }, .{ .x=28, .y=4 }, .{ .x=29, .y=2 }, .{ .x=30, .y=3 },
    .{ .x=31, .y=4 }, .{ .x=32, .y=3 }, .{ .x=33, .y=2 }, .{ .x=34, .y=4 }, .{ .x=35, .y=3 },
    .{ .x=36, .y=2 }, .{ .x=37, .y=3 }, .{ .x=38, .y=4 }, .{ .x=39, .y=3 }, .{ .x=40, .y=2 },
    // Peak ~3-5ms with a reconnect spike
    .{ .x=41, .y=3 }, .{ .x=42, .y=4 }, .{ .x=43, .y=5 }, .{ .x=44, .y=3 }, .{ .x=45, .y=4 },
    .{ .x=46, .y=5 }, .{ .x=47, .y=4 }, .{ .x=48, .y=3 },
    .{ .x=49, .y=87 }, // <-- cache node reconnect / failover
    .{ .x=50, .y=34 }, .{ .x=51, .y=8 }, .{ .x=52, .y=4 },
    .{ .x=53, .y=5 }, .{ .x=54, .y=3 }, .{ .x=55, .y=4 }, .{ .x=56, .y=5 }, .{ .x=57, .y=3 },
    .{ .x=58, .y=4 }, .{ .x=59, .y=5 }, .{ .x=60, .y=4 },
    // Sustained peak ~3-6ms
    .{ .x=61, .y=4 }, .{ .x=62, .y=5 }, .{ .x=63, .y=3 }, .{ .x=64, .y=6 }, .{ .x=65, .y=4 },
    .{ .x=66, .y=5 }, .{ .x=67, .y=3 }, .{ .x=68, .y=5 }, .{ .x=69, .y=6 }, .{ .x=70, .y=4 },
    .{ .x=71, .y=5 }, .{ .x=72, .y=3 }, .{ .x=73, .y=4 }, .{ .x=74, .y=6 }, .{ .x=75, .y=5 },
    .{ .x=76, .y=4 }, .{ .x=77, .y=3 }, .{ .x=78, .y=5 }, .{ .x=79, .y=4 }, .{ .x=80, .y=6 },
    // Afternoon ~3-5ms, large object serialization blip
    .{ .x=81, .y=4 }, .{ .x=82, .y=3 }, .{ .x=83, .y=5 }, .{ .x=84, .y=4 }, .{ .x=85, .y=3 },
    .{ .x=86, .y=5 }, .{ .x=87, .y=4 },
    .{ .x=88, .y=42 }, // <-- large object serialization
    .{ .x=89, .y=6 }, .{ .x=90, .y=4 },
    .{ .x=91, .y=3 }, .{ .x=92, .y=5 }, .{ .x=93, .y=4 }, .{ .x=94, .y=3 }, .{ .x=95, .y=5 },
    .{ .x=96, .y=4 }, .{ .x=97, .y=3 }, .{ .x=98, .y=4 }, .{ .x=99, .y=5 }, .{ .x=100, .y=3 },
    // Evening ~2-5ms
    .{ .x=101, .y=4 }, .{ .x=102, .y=3 }, .{ .x=103, .y=5 }, .{ .x=104, .y=4 }, .{ .x=105, .y=3 },
    .{ .x=106, .y=4 }, .{ .x=107, .y=5 }, .{ .x=108, .y=3 }, .{ .x=109, .y=4 }, .{ .x=110, .y=2 },
    .{ .x=111, .y=4 }, .{ .x=112, .y=3 }, .{ .x=113, .y=5 }, .{ .x=114, .y=4 }, .{ .x=115, .y=3 },
    .{ .x=116, .y=2 }, .{ .x=117, .y=4 }, .{ .x=118, .y=3 }, .{ .x=119, .y=5 }, .{ .x=120, .y=3 },
    // Wind-down ~2-4ms
    .{ .x=121, .y=3 }, .{ .x=122, .y=2 }, .{ .x=123, .y=4 }, .{ .x=124, .y=3 }, .{ .x=125, .y=2 },
    .{ .x=126, .y=3 }, .{ .x=127, .y=4 }, .{ .x=128, .y=2 }, .{ .x=129, .y=3 }, .{ .x=130, .y=2 },
    .{ .x=131, .y=4 }, .{ .x=132, .y=3 }, .{ .x=133, .y=2 }, .{ .x=134, .y=3 }, .{ .x=135, .y=4 },
    .{ .x=136, .y=2 }, .{ .x=137, .y=3 }, .{ .x=138, .y=2 }, .{ .x=139, .y=4 }, .{ .x=140, .y=3 },
    // Late evening ~1-3ms
    .{ .x=141, .y=2 }, .{ .x=142, .y=3 }, .{ .x=143, .y=1 }, .{ .x=144, .y=2 }, .{ .x=145, .y=3 },
    .{ .x=146, .y=2 }, .{ .x=147, .y=1 }, .{ .x=148, .y=3 }, .{ .x=149, .y=2 }, .{ .x=150, .y=1 },
    .{ .x=151, .y=2 }, .{ .x=152, .y=3 }, .{ .x=153, .y=1 }, .{ .x=154, .y=2 }, .{ .x=155, .y=3 },
    .{ .x=156, .y=1 }, .{ .x=157, .y=2 }, .{ .x=158, .y=1 }, .{ .x=159, .y=3 }, .{ .x=160, .y=2 },
    // Night ~1-2ms
    .{ .x=161, .y=1 }, .{ .x=162, .y=2 }, .{ .x=163, .y=1 }, .{ .x=164, .y=2 }, .{ .x=165, .y=1 },
    .{ .x=166, .y=2 }, .{ .x=167, .y=1 }, .{ .x=168, .y=2 }, .{ .x=169, .y=1 }, .{ .x=170, .y=3 },
    .{ .x=171, .y=2 }, .{ .x=172, .y=1 }, .{ .x=173, .y=2 }, .{ .x=174, .y=1 }, .{ .x=175, .y=2 },
    .{ .x=176, .y=1 }, .{ .x=177, .y=2 }, .{ .x=178, .y=1 }, .{ .x=179, .y=3 }, .{ .x=180, .y=2 },
    .{ .x=181, .y=1 }, .{ .x=182, .y=2 }, .{ .x=183, .y=1 }, .{ .x=184, .y=2 }, .{ .x=185, .y=1 },
    .{ .x=186, .y=3 }, .{ .x=187, .y=2 }, .{ .x=188, .y=1 }, .{ .x=189, .y=2 }, .{ .x=190, .y=1 },
    .{ .x=191, .y=2 }, .{ .x=192, .y=1 }, .{ .x=193, .y=2 }, .{ .x=194, .y=3 }, .{ .x=195, .y=1 },
    .{ .x=196, .y=2 }, .{ .x=197, .y=1 }, .{ .x=198, .y=2 }, .{ .x=199, .y=1 }, .{ .x=200, .y=2 },
};

// Workers/background jobs - higher and more variable baseline (~120-280ms),
// because jobs do heavier lifting (image processing, emails, webhooks).
// Spikes from queue backlog, retries, or large batch processing.
const worker_response_time = [_]Chart.Point{
    // Night - few jobs, mostly cron, ~120-160ms
    .{ .x=1, .y=132 }, .{ .x=2, .y=141 }, .{ .x=3, .y=128 }, .{ .x=4, .y=145 }, .{ .x=5, .y=136 },
    .{ .x=6, .y=152 }, .{ .x=7, .y=139 }, .{ .x=8, .y=127 }, .{ .x=9, .y=148 }, .{ .x=10, .y=134 },
    .{ .x=11, .y=143 }, .{ .x=12, .y=129 }, .{ .x=13, .y=151 }, .{ .x=14, .y=137 }, .{ .x=15, .y=146 },
    .{ .x=16, .y=133 }, .{ .x=17, .y=142 }, .{ .x=18, .y=155 }, .{ .x=19, .y=138 }, .{ .x=20, .y=131 },
    // Morning ramp - signup emails, webhook deliveries ~160-220ms
    .{ .x=21, .y=158 }, .{ .x=22, .y=167 }, .{ .x=23, .y=174 }, .{ .x=24, .y=182 }, .{ .x=25, .y=191 },
    .{ .x=26, .y=186 }, .{ .x=27, .y=198 }, .{ .x=28, .y=203 }, .{ .x=29, .y=195 }, .{ .x=30, .y=211 },
    .{ .x=31, .y=206 }, .{ .x=32, .y=218 }, .{ .x=33, .y=213 }, .{ .x=34, .y=207 }, .{ .x=35, .y=222 },
    .{ .x=36, .y=215 }, .{ .x=37, .y=209 }, .{ .x=38, .y=224 }, .{ .x=39, .y=217 }, .{ .x=40, .y=210 },
    // Peak - queue backlog from burst of signups ~200-280ms + major spike
    .{ .x=41, .y=228 }, .{ .x=42, .y=235 }, .{ .x=43, .y=241 }, .{ .x=44, .y=248 }, .{ .x=45, .y=253 },
    .{ .x=46, .y=261 }, .{ .x=47, .y=257 }, .{ .x=48, .y=269 },
    .{ .x=49, .y=872 }, .{ .x=50, .y=1243 }, // <-- queue backlog + retry storm
    .{ .x=51, .y=634 }, .{ .x=52, .y=389 }, .{ .x=53, .y=278 }, // draining
    .{ .x=54, .y=264 }, .{ .x=55, .y=258 },
    .{ .x=56, .y=271 }, .{ .x=57, .y=265 }, .{ .x=58, .y=259 }, .{ .x=59, .y=274 }, .{ .x=60, .y=268 },
    // Sustained peak ~230-275ms
    .{ .x=61, .y=262 }, .{ .x=62, .y=248 }, .{ .x=63, .y=271 }, .{ .x=64, .y=256 }, .{ .x=65, .y=268 },
    .{ .x=66, .y=243 }, .{ .x=67, .y=259 }, .{ .x=68, .y=275 }, .{ .x=69, .y=251 }, .{ .x=70, .y=264 },
    .{ .x=71, .y=247 }, .{ .x=72, .y=258 }, .{ .x=73, .y=242 }, .{ .x=74, .y=267 }, .{ .x=75, .y=253 },
    .{ .x=76, .y=246 }, .{ .x=77, .y=261 }, .{ .x=78, .y=239 }, .{ .x=79, .y=254 }, .{ .x=80, .y=248 },
    // Afternoon - batch image processing blip ~200-250ms
    .{ .x=81, .y=238 }, .{ .x=82, .y=225 }, .{ .x=83, .y=218 }, .{ .x=84, .y=232 }, .{ .x=85, .y=221 },
    .{ .x=86, .y=214 }, .{ .x=87, .y=208 },
    .{ .x=88, .y=478 }, .{ .x=89, .y=367 }, // <-- large batch image resize
    .{ .x=90, .y=234 },
    .{ .x=91, .y=215 }, .{ .x=92, .y=209 }, .{ .x=93, .y=223 }, .{ .x=94, .y=217 }, .{ .x=95, .y=204 },
    .{ .x=96, .y=211 }, .{ .x=97, .y=198 }, .{ .x=98, .y=207 }, .{ .x=99, .y=195 }, .{ .x=100, .y=213 },
    // Evening ~180-220ms
    .{ .x=101, .y=204 }, .{ .x=102, .y=196 }, .{ .x=103, .y=212 }, .{ .x=104, .y=205 }, .{ .x=105, .y=198 },
    .{ .x=106, .y=218 }, .{ .x=107, .y=207 }, .{ .x=108, .y=193 }, .{ .x=109, .y=211 }, .{ .x=110, .y=201 },
    .{ .x=111, .y=189 }, .{ .x=112, .y=205 }, .{ .x=113, .y=197 }, .{ .x=114, .y=186 }, .{ .x=115, .y=194 },
    .{ .x=116, .y=208 }, .{ .x=117, .y=199 }, .{ .x=118, .y=187 }, .{ .x=119, .y=195 }, .{ .x=120, .y=183 },
    // Wind-down ~150-190ms
    .{ .x=121, .y=181 }, .{ .x=122, .y=174 }, .{ .x=123, .y=188 }, .{ .x=124, .y=172 }, .{ .x=125, .y=165 },
    .{ .x=126, .y=178 }, .{ .x=127, .y=169 }, .{ .x=128, .y=158 }, .{ .x=129, .y=174 }, .{ .x=130, .y=163 },
    .{ .x=131, .y=155 }, .{ .x=132, .y=168 }, .{ .x=133, .y=161 }, .{ .x=134, .y=153 }, .{ .x=135, .y=166 },
    .{ .x=136, .y=159 }, .{ .x=137, .y=151 }, .{ .x=138, .y=164 }, .{ .x=139, .y=157 }, .{ .x=140, .y=149 },
    // Late evening ~130-160ms
    .{ .x=141, .y=152 }, .{ .x=142, .y=145 }, .{ .x=143, .y=158 }, .{ .x=144, .y=148 }, .{ .x=145, .y=141 },
    .{ .x=146, .y=154 }, .{ .x=147, .y=143 }, .{ .x=148, .y=137 }, .{ .x=149, .y=149 }, .{ .x=150, .y=142 },
    .{ .x=151, .y=136 }, .{ .x=152, .y=148 }, .{ .x=153, .y=139 }, .{ .x=154, .y=132 }, .{ .x=155, .y=144 },
    .{ .x=156, .y=138 }, .{ .x=157, .y=131 }, .{ .x=158, .y=143 }, .{ .x=159, .y=135 }, .{ .x=160, .y=128 },
    // Night ~120-150ms
    .{ .x=161, .y=134 }, .{ .x=162, .y=127 }, .{ .x=163, .y=141 }, .{ .x=164, .y=133 }, .{ .x=165, .y=126 },
    .{ .x=166, .y=138 }, .{ .x=167, .y=131 }, .{ .x=168, .y=124 }, .{ .x=169, .y=136 }, .{ .x=170, .y=129 },
    .{ .x=171, .y=143 }, .{ .x=172, .y=135 }, .{ .x=173, .y=128 }, .{ .x=174, .y=140 }, .{ .x=175, .y=133 },
    .{ .x=176, .y=126 }, .{ .x=177, .y=138 }, .{ .x=178, .y=131 }, .{ .x=179, .y=124 }, .{ .x=180, .y=137 },
    .{ .x=181, .y=130 }, .{ .x=182, .y=142 }, .{ .x=183, .y=135 }, .{ .x=184, .y=128 }, .{ .x=185, .y=121 },
    .{ .x=186, .y=134 }, .{ .x=187, .y=127 }, .{ .x=188, .y=139 }, .{ .x=189, .y=132 }, .{ .x=190, .y=125 },
    .{ .x=191, .y=137 }, .{ .x=192, .y=130 }, .{ .x=193, .y=123 }, .{ .x=194, .y=135 }, .{ .x=195, .y=128 },
    .{ .x=196, .y=141 }, .{ .x=197, .y=134 }, .{ .x=198, .y=127 }, .{ .x=199, .y=139 }, .{ .x=200, .y=132 },
};// zig fmt: on

const Route = struct {
    id: []const u8,
    url: []const u8,
    total: f32,
};

const routes_columns = [_]Column(Route){
    Column(Route){
        .title = "ID",
        .key = "id",
        .width = 20,
    },
    Column(Route){
        .title = "URL",
        .key = "url",
    },
    Column(Route){
        .title = "Total",
        .key = "total",
        .render = renderTotal,
    },
};

fn renderTotal(route: *Route) void {
    TextFmt("{d}K", .{route.total})
        .end();
}

const RoutesTable = Table(Route, &routes_columns, .{
    // .actions = &[_]Action(Route){
    //     .{ .label = "View", .on_action = handleViewException, .icon = .eye },
    //     .{ .label = "Report", .on_action = handleRefundException, .icon = .arrow_counterclockwise },
    //     .{ .label = "Delete", .on_action = handleDeleteException, .icon = .trash },
    // },
});

var routes_table: RoutesTable = undefined;

var routes = [_]Route{
    .{ .id = "5a58cf5b-3c1f-492c-9eb9-a21909f466fe", .url = "/docs/vapor", .total = 1.1 },
    .{ .id = "dfc3eeba-77bd-4428-98fb-1b102b51c3a2", .url = "/senet/products/{uuid}", .total = 1.4 },
    .{ .id = "48afd232-a053-45d5-908d-6f64548c8608", .url = "/ui/components", .total = 1.2 },
    .{ .id = "2a7d203b-530d-4ab8-b08a-a6c81e5e73bc", .url = "/kyber", .total = 3.2 },
    .{ .id = "c686f2c9-c878-46e2-93e2-2bad28ff18cc", .url = "https://github.com/vic-augustrokx-nellemann/tether-website", .total = 9.2 },
    .{ .id = "273da50d-ae9c-45b9-b15e-d05869366676", .url = "https://github.com/vic-augustrokx-nellemann/tether-website", .total = 2.2 },
    .{ .id = "64264523-77dc-4d90-bc10-16a341a4c903", .url = "https://github.com/vic-augustrokx-nellemann/tether-website", .total = 1.2 },
    .{ .id = "05607b6f-937b-4d30-a901-400d99647589", .url = "https://github.com/vic-augustrokx-nellemann/tether-website", .total = 1.2 },
    .{ .id = "5d2b6812-902f-424b-8523-cbbb1b953268", .url = "https://github.com/vic-augustrokx-nellemann/tether-website", .total = 1.2 },
    .{ .id = "b3ab0c88-7f37-4b4d-8796-e889f1a3d15a", .url = "https://github.com/vic-augustrokx-nellemann/tether-website", .total = 1.2 },
};

var progress_bar: ProgressBar = undefined;

const TimeRange = enum {
    today,
    last_7d,
    last_30d,
    last_90d,
    custom,

    pub fn label(self: TimeRange) []const u8 {
        return switch (self) {
            .today => "Today",
            .last_7d => "Last 7 days",
            .last_30d => "Last 30 days",
            .last_90d => "Last 90 days",
            .custom => "Custom",
        };
    }
};

const Environment = enum {
    production,
    staging,
    development,
};

var time_range_select: Opaque.Select(TimeRange) = undefined;
var select_environment: Opaque.Select(Environment) = undefined;

pub fn init() void {
    Vapor.Page(.{ .route = "/overview" }, render, null);
    const chart_color: Vapor.Types.Color = .transparentize(.palette(.text_color), 0.1);
    initSampleData();
    SchemaPanel.fetchScehmasDetails();
    const width: f32 = Vapor.lib.browser_width;

    progress_bar = ProgressBar.init(Vapor.arena(.persist), .{
        .width = @intFromFloat(width * 0.12),
        .height = 6,
        .color = .palette(.tint),
        .background = .transparentize(.palette(.text_color), 0.1),
    });
    progress_bar.setProgress(0.5);

    // const shadow_color: Vapor.Types.Color = .transparentize(.palette(.tint), 0.3);
    // const hovered_color: Vapor.Types.Color = .hex("#222160");
    const hovered_color: Vapor.Types.Color = .palette(.tint);

    const series_options = Chart.SeriesOptions{
        .color = chart_color,
        // .show_shadow = true,
        // .shadow_color = shadow_color,
        .hovered_color = hovered_color,
    };

    rest_chart = .init(Vapor.arena(.persist), .{
        .height = 220,
        .width = 280,
        .margin = .{ .top = 20, .bottom = 0, .left = 0, .right = 0 }, // Defaults
        .palette = .{ .colors = &.{ "#6366f1", "#10b981", "#f59e0b" } },
    });
    rest_chart.addSeries(.bar, "REST", &rest_requests, series_options) catch unreachable;
    // rest_chart.build() catch unreachable;

    auth_chart = .init(Vapor.arena(.persist), .{
        .height = 220,
        .width = 280,
        .margin = .{ .top = 20, .bottom = 0, .left = 0, .right = 0 }, // Defaults
        .palette = .{ .colors = &.{ "#6366f1", "#10b981", "#f59e0b" } },
    });
    auth_chart.addSeries(.bar, "Auth", &auth_requests, series_options) catch unreachable;
    // auth_chart.build() catch unreachable;

    storage_chart = .init(Vapor.arena(.persist), .{
        .height = 220,
        .width = 280,
        .margin = .{ .top = 20, .bottom = 0, .left = 0, .right = 0 }, // Defaults
        .palette = .{ .colors = &.{ "#6366f1", "#10b981", "#f59e0b" } },
    });
    storage_chart.addSeries(.bar, "Storage", &storage_requests, series_options) catch unreachable;
    // storage_chart.build() catch unreachable;

    error_chart = .init(Vapor.arena(.persist), .{
        .height = 220,
        .width = 280,
        .margin = .{ .top = 20, .bottom = 0, .left = 0, .right = 0 }, // Defaults
        .palette = .{ .colors = &.{ "#6366f1", "#10b981", "#f59e0b" } },
    });
    error_chart.addSeries(.bar, "Error", &error_requests, series_options) catch unreachable;
    // error_chart.build() catch unreachable;

    http_chart = .init(Vapor.arena(.persist), .{
        .height = 320,
        .width = @intFromFloat(width * 0.9),
        .palette = .{ .colors = &.{ "#6366f1", "#10b981", "#f59e0b" } },
    });
    http_chart.addSeries(.stacked_bar, "GET", &http_requests, .{
        .color = get_color,
        .bar_radius = 0,
    }) catch unreachable;
    http_chart.xAxis(.{ .label = "Time", .tick_count = 4 });
    http_chart.yAxis(.{ .label = "Requests", .tick_count = 5 });

    http_chart.legend(.{
        .position = .top_right,
        .direction = .row,
        .text_color = .palette(.text_color),
        .fields = &.{
            // .{ .title = "1/2/3XX", .color = gray, .background = gray },
            // .{ .title = "GET", .color = get_color, .background = get_color },
            .{ .title = "POST", .color = post_color, .background = post_color },
            .{ .title = "PATCH", .color = patch_color, .background = patch_color },
        },
    });

    // http_chart.build() catch unreachable;

    response_times_chart = .init(Vapor.arena(.persist), .{
        .height = 320,
        .width = @intFromFloat(width * 0.9),
        .show_line = true,
        .margin = .{ .bottom = 0 },
    });

    response_times_chart.addSeries(.line, "GET", &api_response_time, .{
        .color = api_color,
        .bar_radius = 0,
        .show_dots = false,
        .stroke_width = 2,
    }) catch unreachable;

    response_times_chart.addSeries(.line, "POST", &auth_response_time, .{
        .color = auth_color,
        .bar_radius = 0,
        .show_dots = false,
        .stroke_width = 2,
    }) catch unreachable;

    response_times_chart.addSeries(.line, "PATCH", &db_response_time, .{
        .color = db_color,
        .bar_radius = 0,
        .show_dots = false,
        .stroke_width = 2,
    }) catch unreachable;

    response_times_chart.addSeries(.line, "CACHE", &cache_response_time, .{
        .color = cache_color,
        .bar_radius = 0,
        .show_dots = false,
        .stroke_width = 2,
    }) catch unreachable;

    response_times_chart.addSeries(.line, "WORKER", &worker_response_time, .{
        .color = .hex("#ff990a"),
        .bar_radius = 0,
        .show_dots = false,
        .stroke_width = 2,
    }) catch unreachable;

    response_times_chart.xAxis(.{ .tick_count = 12, .show_axis_line = false, .show_axis_ticks = false });
    response_times_chart.yAxis(.{ .tick_count = 10, .show_axis_line = false });
    response_times_chart.legend(.{
        .position = .top_right,
        .direction = .row,
        .text_color = .palette(.text_color),
    });
    // response_times_chart.build() catch unreachable;

    memory_chart = Chart.init(Vapor.arena(.persist), .{
        .height = 42,
        .width = @intFromFloat(width * 0.12),
        .margin = .{ .top = 0, .bottom = 0, .left = 0, .right = 0 }, // Defaults
    });
    memory_chart.addSeries(.bar, "Memory", &error_requests, .{ .color = .palette(.text_color) }) catch unreachable;
    // memory_chart.build() catch unreachable;

    const x_config = Chart.AxisConfig{
        .label = "",
        .tick_count = 4,
        .show_axis_ticks = false,
        .color = .palette(.border_color_light),
        .show_axis_line = false,
        .scale = .{ .padding = 0, .domain = .auto_zero },
    };

    const config = Chart.Config{
        .height = 160,
        .width = @intFromFloat(width * 0.29),
        .show_bottom_line = true,
        .show_line = true,
        .margin = .{ .top = 0, .bottom = 0 },
    };

    bandwidth_chart = .init(Vapor.arena(.persist), config);

    bandwidth_chart.addSeries(.line, "Bandwidth", &api_response_time, .{
        .color = .hex("#0062d1"),
        .bar_radius = 0,
        .show_dots = false,
        .stroke_width = 2,
    }) catch unreachable;

    bandwidth_chart.addSeries(.line, "Latency", &worker_response_time, .{
        .color = .hex("#ff990a"),
        .bar_radius = 0,
        .show_dots = false,
        .stroke_width = 2,
    }) catch unreachable;

    bandwidth_chart.xAxis(x_config);
    bandwidth_chart.yAxis(.{ .label = "Requests", .tick_count = 2, .show_axis_line = false });
    // bandwidth_chart.build() catch unreachable;

    latency_chart = .init(Vapor.arena(.persist), config);

    latency_chart.addSeries(.line, "Latency", &auth_response_time, .{
        .color = api_color,
        .bar_radius = 0,
        .show_dots = false,
        .stroke_width = 2,
    }) catch unreachable;

    latency_chart.xAxis(x_config);
    latency_chart.yAxis(.{ .label = "Requests", .tick_count = 3, .show_axis_line = false });
    // latency_chart.build() catch unreachable;

    middleware_chart = .init(Vapor.arena(.persist), config);

    middleware_chart.addSeries(.line, "Middleware", &worker_response_time, .{
        .color = api_color,
        .bar_radius = 0,
        .show_dots = false,
        .stroke_width = 2,
    }) catch unreachable;

    middleware_chart.xAxis(x_config);
    middleware_chart.yAxis(.{ .label = "Requests", .tick_count = 2, .show_axis_line = false });

    // middleware_chart.build() catch unreachable;

    fast_data_transfer_chart = .init(Vapor.arena(.persist), config);

    fast_data_transfer_chart.addSeries(.line, "GET", &api_response_time, .{
        .color = api_color,
        .bar_radius = 0,
        .show_dots = false,
        .stroke_width = 2,
    }) catch unreachable;

    fast_data_transfer_chart.xAxis(x_config);
    fast_data_transfer_chart.yAxis(.{ .label = "Requests", .tick_count = 2, .show_axis_line = false });

    // fast_data_transfer_chart.build() catch unreachable;

    routes_table.init(&routes);

    time_range_select = .fromItems(&.{
        .{ .value = .last_7d, .label = "Last 7 days" },
        .{ .value = .last_30d, .label = "Last 30 days" },
        .{ .value = .last_90d, .label = "Last 90 days" },
        .{ .value = .custom, .label = "Custom Range" },
    });
    time_range_select.border = .sharp(.tblr(1, 1, 1, 1), .palette(.border_color_light));
    time_range_select.selected_border = .sharp(.tblr(1, 1, 1, 1), .palette(.tint));
    time_range_select.shadow = .{ .color = .transparent };
    time_range_select.height = .px(32);
    time_range_select.trigger = "Time Range";

    select_environment = .fromItems(&.{
        .{ .value = .production, .label = "Production" },
        .{ .value = .staging, .label = "Staging" },
        .{ .value = .development, .label = "Development" },
    });
    select_environment.border = .sharp(.tblr(1, 1, 1, 1), .palette(.border_color_light));
    select_environment.selected_border = .sharp(.tblr(1, 1, 1, 1), .palette(.tint));
    select_environment.shadow = .{ .color = .transparent };
    select_environment.height = .px(32);
    select_environment.trigger = "Environment";
}

// Import UI Components

fn Panel(title: []const u8, description: []const u8, chart: *Chart, icon: *const Vapor.IconTokens) void {
    Stack()
        .hw(.grow, .grow)
        .padding(.all(16))
        .radius(.all(12))
        .spacing(12)
        // .background(.hex("#fbfbfc"))
        .border(.sharp(.tblr(1, 1, 1, 1), .palette(.text_color)))
        .borderStyle(.dashed)
        // .newShadow(Vapor.Types.NewShadow.init()
        //     .drop(0, 4, 6, .transparentizeHex(.palette(.text_color), 0.1)))
        .children({
        Box()
            .layout(.left_center)
            .spacing(8)
            .children({
            Icon(icon)
                .height(.px(32))
                .width(.px(32))
                .layout(.center)
                .background(.hex("#1C1917"))
                .font(14, 300, .white)
                .end();
            Text(title)
                .font(14, 300, Theme.text)
                .end();
        });
        Text(description)
            .fontFamily("IBM Plex Mono,monospace")
            .font(22, 100, Theme.text)
            .end();
        Stack()
            .width(.percent(100))
            .layout(.center)
            .children({
            chart.render();
            const date = Vapor.DateTime.now().format(Vapor.arena(.frame)) catch "";
            Box()
                .width(.percent(100))
                .layout(.x_even_center)
                .children({
                Vapor.Code(date)
                    .font(14, 300, Theme.text_muted).end();
                // Vapor.Code(date)
                //     .font(14, 300, Theme.warning).end();
            });
        });
    });
}

fn Trigger(_: *Tabs, name: []const u8, is_active: bool) void {
    TextFmt("{{{s}}}", .{Vapor.utils.toLowerCase(name, .frame)})
        .pointer()
        .fontFamily("IBM Plex Sans,monospace")
        .font(16, 300, if (is_active) Theme.text else Theme.text_secondary)
        .end();
}

fn toUpperReplaceUnderScore(str: []const u8) []const u8 {
    const replaced = Vapor.utils.stringReplace(str, "_", " ", .frame);
    const upper = Vapor.utils.firstLetterToUpper(replaced, .frame);
    return upper;
}

fn DatabaseDetails() void {
    Stack()
        .width(.expand)
        .height(.percent(80))
        .spacing(16)
        .layout(.top_left)
        .pos(.relative)
        .children({
        Text("Table Details")
            .font(16, 300, .palette(.text_color))
            .end();
        Box()
            .width(.expand)
            .height(.percent(100))
            .layout(.top_left)
            .wrap(.wrap)
            .spacing(32)
            .children({
            if (SchemaPanel.schema_details) |sc| {
                var itr = sc.iterator();
                while (itr.next()) |entry| {
                    const table_name = entry.key_ptr.*;
                    const table_schema = entry.value_ptr;
                    Stack()
                        .padding(.all(8))
                        .children({
                        Box()
                            .layout(.left_center)
                            .spacing(4)
                            .items(.{
                            Icon(.database)
                                .font(18, 100, .palette(.text_color)),
                            Text(table_name)
                                .font(18, 100, .palette(.text_color)),
                        });
                        for (table_schema.rows.items) |row| {
                            Box().pl(22)
                                .width(.percent(100))
                                .layout(.left_center)
                                .spacing(8)
                                .items(.{
                                Vapor.TextFmt("{s}:", .{toUpperReplaceUnderScore(row.name)})
                                    .font(16, 100, .palette(.text_color)),
                                Text(row.value)
                                    .font(16, 100, .palette(.text_color)),
                            });
                        }
                    });
                }
            }
        });
    });
}

fn SlowQueries() void {
    Stack()
        .width(.expand)
        .height(.percent(40))
        .spacing(16)
        .layout(.top_left)
        .pos(.relative)
        .children({
        Text("Critcial Queries")
            .font(16, 300, .palette(.text_color))
            .end();
        Stack()
            .width(.expand)
            .height(.expand)
            .padding(.tblr(12, 48, 8, 8))
            .spacing(8)
            .scroll(.scroll_y())
            .children({
            for (0..16) |_| {
                Box()
                    .width(.percent(100))
                    .padding(.xy(12, 10))
                    .border(.simple(.palette(.text_color)))
                    .duration(100)
                    .hover(.{
                        .transform = .translate(-4, -4, .px),
                        .shadow = .card(.palette(.text_color)),
                    })
                    .layout(.left_center)
                    .spacing(12)
                    .items(.{
                    Icon(.sign_turn_slight_right)
                        .fontSize(16),
                    Text("insert into public.children (child_id,first_name,date_of_birth,sex,birth_weight,birth_length,number_of_older_siblings,name_of_other_parent,hub_id,date_of_registry,mom_id,code) select child_id,first_name,date_of_birth,sex,birth_weight,birth_length,number_of_older_siblings,name_of_other_parent,hub_id,date_of_registry,mom_id,code from jsonb_populate_recordset($1::public.children, $2)")
                        .ellipsis(.dot)
                        .font(14, 300, null),
                });
            }
        });
        Box()
            .pos(.bl(.px(0), .px(0), .absolute)) // bottom-left
            .width(.percent(100))
            .height(.px(72)) // just the fade height, not 100%
            .layer(.gradient(.linear, .to_bottom, &.{ .transparent, .palette(.background) }))
            .inlineStyle("pointer-events: none;", .{})
            .children({});
    });
}

fn Count() void {
    const Token = struct {
        pub fn render(title: []const u8, comptime fmt: []const u8, args: anytype) void {
            Stack()
                .layout(.left_center)
                .children({
                Stack()
                    .pos(.relative)
                    .children({
                    Stack()
                        .inlineStyle("-webkit-text-stroke: 2px black;", .{})
                        .spacing(4)
                        .layout(.left_center)
                        .children({
                        TextFmt(fmt, args)
                            .fontFamily("Montserrat")
                            .font(42, 600, Theme.text).end();
                    });

                    Stack()
                        .pos(.tl(.px(0), .px(0), .absolute))
                        .spacing(4)
                        .layout(.left_center)
                        .children({
                        TextFmt(fmt, args)
                            .fontFamily("Montserrat")
                            .font(42, 600, Theme.bg_base.color).end();
                    });
                });
                Text(title)
                    .fontFamily("IBM Plex Mono,monospace")
                    .font(18, 300, Theme.text).end();
            });
        }
    }.render;

    Box()
        .width(.percent(100))
        .padding(.all(16))
        // .border(.tb(.palette(.border_color_light)))
        // .layer(.dot(0.5, 4, .hex("#d8d8dc")))
        .layout(.x_even_center)
        .spacing(16)
        .children({
        Token("Total Users", "{d}", .{13129});
        Token("Active Users", "{d}", .{13129});
        Token("Websocket Conns", "{d}", .{3459});
        Token("Unresolved Errors", "{d}", .{131});
    });
}

const Severity = enum {
    low,
    medium,
    high,
    urgent,

    pub fn color(self: Severity) Vapor.Types.Color {
        return switch (self) {
            .low => .hex("#1E00FF"),
            .medium => .hex("#FFD900"),
            .high => .hex("#C300FF"),
            .urgent => .palette(.danger),
        };
    }

    pub fn label(self: Severity) []const u8 {
        return switch (self) {
            .low => "Low",
            .medium => "Medium",
            .high => "High",
            .urgent => "Urgent",
        };
    }

    pub fn icon(self: Severity) *const Vapor.IconTokens {
        return switch (self) {
            .low => .flag,
            .medium => .flag_fill,
            .high => .exclamation_circle,
            .urgent => .exclamation_triangle_fill,
        };
    }
};

const Method = enum {
    GET,
    POST,
    PUT,
    DELETE,
};

const ErrorRequest = struct {
    id: []const u8,
    method: Method = .GET,
    url: []const u8,
    duration: u32,
    timestamp: i64 = 0,
    severity: Severity = .low,
    row_count: usize = 0,
    error_message: []const u8 = "",
};

var requests_data: Vapor.Array(ErrorRequest) = undefined;

fn initSampleData() void {
    requests_data = Vapor.Array(ErrorRequest).init(Vapor.arena(.persist));
    requests_data.appendSlice(&.{
        ErrorRequest{ .id = "5a58cf5b-3c1f-492c-9eb9-a21909f466fe", .method = .GET, .url = "/docs/vapor", .duration = 100, .timestamp = 1676902600, .severity = .low, .row_count = 22, .error_message = "Table 'users' doesn't exist" },
        ErrorRequest{ .id = "dfc3eeba-77bd-4428-98fb-1b102b51c3a2", .method = .POST, .url = "/api/sql_raw", .duration = 200, .timestamp = 1987902600, .severity = .high, .row_count = 904, .error_message = "Auth failed on user" },
        ErrorRequest{ .id = "48afd232-a053-45d5-908d-6f64548c8608", .method = .POST, .url = "/api/users", .duration = 150, .timestamp = 1187902600, .severity = .low, .row_count = 105, .error_message = "User attempted to overflow buffer" },
        ErrorRequest{ .id = "2a7d203b-530d-4ab8-b08a-a6c81e5e73bc", .method = .DELETE, .url = "/docs/senet", .duration = 250, .timestamp = 1626902600, .severity = .medium, .row_count = 16, .error_message = "Bot detected" },
        ErrorRequest{ .id = "c686f2c9-c878-46e2-93e2-2bad28ff18cc", .method = .GET, .url = "/dashboard/projects", .duration = 100, .timestamp = 1600902600, .severity = .urgent, .row_count = 507, .error_message = "404 Api not found" },
    }) catch |err| std.log.err("Failed to init requests_data: {any}", .{err});
}

fn formatTimestamp(ts: i64) []const u8 {
    const dt = Vapor.DateTime.fromTimestamp(ts) catch return "unknown";
    return Vapor.fmtArena("{d:0>2}:{d:0>2}:{d:0>2}", .{ dt.hour, dt.minute, dt.second }, .frame);
}

fn showDetailSheet(_: *ErrorRequest) void {}

fn RequestLogs() void {
    Stack()
        .width(.percent(100))
        .height(.expand)
        .padding(.xy(0, 28))
        .spacing(8)
        .layout(.x_even_center)
        .pos(.relative)
        .children({
        Text("Critical Logs")
            .font(14, 100, .palette(.text_color))
            .end();
        Stack()
            .width(.expand)
            .height(.expand)
            .padding(.vertical(12))
            .spacing(4)
            .scroll(.scroll_y())
            .children({
            for (requests_data.items) |*entry| {
                // const is_error = entry.status == ;

                Box()
                    .width(.expand)
                    .border(.simple(.palette(.text_color)))
                    .padding(.xy(10, 8))
                    .spacing(8)
                    .wrap(.wrap)
                    .children({

                    // ── Top row: status badge + timestamp ──
                    Box()
                        .width(.percent(100))
                        .layout(.x_between_center)
                        .padding(.horizontal(4))
                        .children({
                        Box()
                            .layout(.left_center)
                            .spacing(6)
                            .items(.{
                            // Status dot
                            // Vapor.Spacer(8)
                            //     .radius(.all(2))
                            //     .background(.{ .color = entry.severity.color() })
                            //     .size(.square_px(8)),
                            Text(entry.severity.label())
                                .font(12, 300, .palette(.text_color)),
                            Text(entry.url)
                                .font(12, 300, .palette(.text_color))
                                .fontFamily("IBM Plex Mono,monospace"),
                        });
                        Text(formatTimestamp(entry.timestamp))
                            .font(12, 300, .palette(.text_color))
                            .end();
                    });

                    // ── SQL preview ──
                    Box()
                        .width(.percent(100))
                        .layout(.x_between_center)
                        .items(.{

                        // ── Error message (if any) ──
                        Text(entry.error_message)
                            .font(12, 300, .hex("#ef4444")),
                    });

                    // ── Action buttons ──
                    Box()
                        .width(.percent(100))
                        .layout(.x_between_center)
                        .spacing(4)
                        .children({
                        TextFmt("Affected Rows: {d}", .{entry.row_count})
                            .font(12, 300, .palette(.text_color)).end();

                        Vapor.ButtonCtx(showDetailSheet, .{entry})
                            .layout(.left_center)
                            .padding(.xy(8, 4))
                            .spacing(8)
                            .pointer()
                            .textColor(.palette(.text_color))
                            .hover(.{ .background = .palette(.tint), .text_color = .palette(.background) })
                            .children({
                            Icon(.terminal)
                                .fontSize(12)
                                .end();
                            Text("Details")
                                .fontSize(12)
                                .fontFamily("IBM Plex Mono,monospace")
                                .end();
                        });
                        // Vapor.ButtonCtx(saveAsQuery, .{entry})
                        //     .padding(.xy(8, 4))
                        //     .pointer()
                        //     .textColor(.palette(.text_color))
                        //     .hover(.{ .background = .palette(.tint), .text_color = .palette(.background) })
                        //     .children({
                        //     Icon(.floppy)
                        //         .fontSize(12)
                        //         .end();
                        //     Text("Save")
                        //         .fontSize(12)
                        //         .fontFamily("IBM Plex Mono,monospace")
                        //         .end();
                        // });
                        // Vapor.ButtonCtx(deleteEntry, .{entry})
                        //     .padding(.xy(8, 4))
                        //     .pointer()
                        //     .textColor(.palette(.text_color))
                        //     .hover(.{ .background = .hex("#ef4444"), .text_color = .palette(.background) })
                        //     .children({
                        //     Icon(.trash)
                        //         .fontSize(12)
                        //         .end();
                        //     Text("Delete")
                        //         .fontSize(12)
                        //         .fontFamily("IBM Plex Mono,monospace")
                        //         .end();
                        // });
                    });
                });
            }
        });
        // Gradient overlay - sibling to scroll, not child
        Box()
            .pos(.bl(.px(0), .px(0), .absolute)) // bottom-left
            .width(.percent(100))
            .height(.px(72)) // just the fade height, not 100%
            .layer(.gradient(.linear, .to_bottom, &.{ .transparent, .palette(.background) }))
            .inlineStyle("pointer-events: none;", .{})
            .children({});
    });
}

fn ChartPanel(title: []const u8, sub_title: []const u8, requests_count: f32, chart: *Chart) void {
    Stack()
        .width(.percent(50))
        .layout(.left_center)
        .border(.simple(.palette(.text_color)))
        .borderStyle(.dashed)
        .padding(.all(16))
        .items(.{
        Text(title).font(20, 600, .palette(.text_color)),
        Text(sub_title).font(14, 300, .palette(.text_color)),
        TextFmt("{d:.2}K", .{requests_count}).font(14, 600, .palette(.text_color)),
        chart.render(),
    });
}

fn Metrics() void {
    Stack()
        .width(.percent(100))
        .padding(.all(28))
        .height(.percent(100))
        .spacing(8)
        .layout(.x_even_center)
        .pos(.relative)
        .children({
        Text("Metrics")
            .fontFamily("Bruno Ace")
            .font(28, 300, .palette(.text_color))
            .border(.bottom(1, .palette(.border_color_light)))
            .end();
        Box()
            .width(.percent(100))
            .height(.expand)
            .padding(.vertical(12))
            .layout(.top_center)
            .spacing(32)
            .padding(.vertical(16))
            .children({
            Box()
                .width(.percent(100))
                .wrap(.wrap)
                .spacing(16)
                .columns(2)
                .children({
                Box()
                    .width(.percent(100))
                    .layout(.x_between_center)
                    .spacing(8)
                    .children({
                    Text("Requests").font(18, 300, .palette(.text_color)).end();
                    Box().width(.percent(30)).spacing(8).children({
                        select_environment.render();
                        time_range_select.render();
                    });
                });
                ChartPanel("Requests", "Invocations", @as(f32, @floatFromInt(api_response_time.len)) / 1000.0, &bandwidth_chart);
                ChartPanel("Latency", "Invocations", @as(f32, @floatFromInt(auth_response_time.len)) / 1000.0, &latency_chart);
                ChartPanel("Middleware", "Invocations", @as(f32, @floatFromInt(worker_response_time.len)) / 1000.0, &middleware_chart);
                ChartPanel("Fast Data Transfer", "Invocations", @as(f32, @floatFromInt(worker_response_time.len)) / 1000.0, &fast_data_transfer_chart);
                const width: Vapor.Types.Sizing = .percent(50 / 4);
                Box()
                    .width(.percent(100))
                    .layout(.x_between_center)
                    .spacing(8)
                    // .border(.simple(.palette(.text_color)))
                    // .shadow(.{ .top = 4, .left = 4, .blur = 0, .color = .palette(.text_color) })
                    .children({
                    Stack().width(.percent(100)).children({
                        Box().width(.expand).background(.palette(.text_color)).padding(.all(8)).spacing(8).items(.{
                            Text("Service").font(18, 300, .palette(.background)).width(.percent(50)),
                            Text("Requests").font(18, 300, .palette(.background)).width(width),
                            Text("Transfer In").font(18, 300, .palette(.background)).width(width),
                            Text("Transfer Out").font(18, 300, .palette(.background)).width(width),
                            Text("Total Transfer").font(18, 300, .palette(.background)).width(width),
                        });

                        Box().width(.expand).padding(.all(8)).spacing(8).border(.simple(.palette(.text_color))).items(.{
                            Text("Tranquil").font(18, 300, .palette(.text_color)).width(.percent(50)),
                            TextFmt("{d:.2}K", .{1.4}).font(16, 100, .palette(.text_color)).width(width),
                            TextFmt("{d:.2}MB", .{1.4}).font(16, 100, .palette(.text_color)).width(width),
                            TextFmt("{d:.2}MB", .{1.4}).font(16, 100, .palette(.text_color)).width(width),
                            TextFmt("{d:.2}MB", .{1.4}).font(16, 100, .palette(.text_color)).width(width),
                        });
                    });
                });
            });
        });
    });
}

const Status = enum {
    healthy,
    degraded,
    unhealthy,
    last_backup,
    last_migration,
    recent_branch,

    pub fn title(self: Status) []const u8 {
        return switch (self) {
            .healthy => "Status",
            .degraded => "Status",
            .unhealthy => "Status",
            .last_backup => "Last Backup",
            .last_migration => "Last Migration",
            .recent_branch => "Recent Branch",
        };
    }

    pub fn value(self: Status) []const u8 {
        return switch (self) {
            .healthy => "Healthy",
            .degraded => "Degraded",
            .unhealthy => "Unhealthy",
            .last_backup => "2022-01-01",
            .last_migration => "2022-01-01",
            .recent_branch => "main",
        };
    }

    pub fn icon(self: Status) *const Vapor.IconTokens {
        return switch (self) {
            .healthy => .activity,
            .degraded => .exclamation_circle,
            .unhealthy => .exclamation_triangle,
            .last_backup => .database,
            .last_migration => .clock,
            .recent_branch => .diagram_3,
        };
    }
};

fn StatusBox(status: Status) void {
    Box()
        .layout(.left_center).width(.percent(45)).spacing(16).items(.{
        Box()
            .duration(100)
            .hover(.{
                .shadow = .{ .top = 8, .left = 8, .blur = 0, .color = .palette(.tint) },
                .border = .simple(.palette(.tint)),
                .text_color = .palette(.tint),
                .transform = .translate(-4, -4, .px),
            })
            .shadow(.card(.palette(.text_color)))
            .size(.px(72)).layout(.center).border(.simple(.palette(.text_color))).items(.{
            Icon(status.icon()).font(24, 300, null),
        }),
        Stack().items(.{
            Text(status.title()).font(16, 300, .palette(.light_text)),
            Text(status.value()).font(18, 300, .palette(.text_color)),
        }),
    });
}

fn TitleTrigger() void {
    Box()
        .layout(.left_center)
        .spacing(8)
        .items(.{
        Icon(.plugin).font(18, 300, .palette(.text_color)),
        Text("https://tranquil.run").font(18, 300, .palette(.text_color)),
    });
}

fn copy(text: []const u8) void {
    Vapor.Clipboard.copy(text);
    Toast.success(.{ .title = "Copied", .description = "Token copied to clipboard" });
}

fn token(text: []const u8) void {
    ButtonCtx(copy, .{text})
        .layout(.left_center)
        .padding(.all(4))
        .border(.simple(.palette(.border_color_light)))
        .width(.expand)
        .hover(.{
            .background = .palette(.highlight_color),
        })
        .children({
        Text(text)
            .fontFamily("Barlow")
            .font(16, 300, .palette(.text_color))
            .ellipsis(.dot)
            .end();
    });
}

fn Keys() void {
    const width: f32 = 512;
    Stack()
        .layout(.top_left)
        .spacing(8)
        .background(.palette(.background))
        .width(.px(width))
        .zIndex(1000)
        .height(.px(256))
        .mr(-width)
        .padding(.all(8))
        .border(.simple(.palette(.border_color_light)))
        .items(.{
        Text("Token").font(16, 600, .palette(.text_color)),
        token("eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"),
        Text("Database URL").font(16, 600, .palette(.text_color)),
        token("postgres://localhost:5432/tranquil"),
    });
}

pub fn render() void {
    Stack()
        .width(.percent(100))
        .height(.percent(100))
        .padding(.all(28))
        .spacing(64)
        .children({
        Box()
            .width(.percent(100))
            .spacing(32)
            .height(.percent(70))
            .layout(.x_even_center)
            .padding(.xy(64, 16))
            .items(.{
            Stack()
                .width(.percent(50))
                .height(.percent(100))
                .spacing(32)
                .layout(.left_center)
                .items(.{
                Stack()
                    .width(.percent(50))
                    .spacing(8)
                    .items(.{
                    Text("Tranquil")
                        .animationEnter("text-glitch-chromatic")
                        .fontFamily("Bruno Ace")
                        // .inlineStyle("-webkit-text-stroke: 10px black;", .{})
                        .font(52, 100, .palette(.text_color)),
                    Tooltip.create(.{
                        .position = .bottom_left,
                        .stroke_color = .transparent,
                        .background = .transparent,
                        .border = .none,
                    }).Trigger(TitleTrigger, .{})
                        .Component(Keys, .{})
                        .end(),
                }),
                Box().wrap(.wrap).width(.percent(100)).spacing(32).items(.{
                    StatusBox(.healthy),
                    StatusBox(.last_backup),
                    StatusBox(.last_migration),
                    StatusBox(.recent_branch),
                }),
            }),

            Stack()
                .width(.percent(50))
                .height(.percent(50))
                .spacing(32)
                .layout(.right_center)
                .items(.{
                Stack()
                    .width(.percent(100))
                    .height(.percent(100))
                    // .layer(.line(8, 14, .diagonal_up, .palette(.text_color)))
                    .layer(.dot(2, 12, .hex("#222160")))
                    .layout(.center)
                    .items(.{
                    Stack()
                        .layout(.left_center)
                        .background(.palette(.background))
                        .border(.simple(.palette(.border_color_light)))
                        .width(.percent(50))
                        .padding(.all(16))
                        .newShadow(Vapor.Types.NewShadow.init()
                            .inset(0, -2, .transparentizeHex(.black, 0.3))
                            .drop(0, 1, 3, .transparentizeHex(.black, 0.1)))
                        .spacing(8)
                        .items(.{
                        Box()
                            .layout(.x_between_center)
                            .width(.percent(100))
                            .items(.{
                            Icon(.geo).font(24, 300, .palette(.text_color)),
                            TextFmt("Location: {s}", .{"USA"}).font(16, 300, .palette(.text_color)),
                        }),
                        Text("Primary Database").font(18, 300, .palette(.text_color)),
                    }),
                }),
            }),
        });

        Box()
            .width(.percent(100))
            .layout(.top_left)
            .direction(.column)
            .spacing(20)
            .children({
            // Main chart
            Box()
                .width(.percent(100))
                // .height(.percent(100))
                .padding(.all(16))
                .direction(.row)
                .layout(.x_between)
                // .border(.round(.palette(.border_color_light), .all(12)))
                .background(Theme.bg_base)
                .spacing(8)
                .children({
                const databse_description = Vapor.fmtln("{d}", .{2093});
                Panel("API Response", databse_description, &rest_chart, .broadcast);

                const auth_description = Vapor.fmtln("{d}", .{343});
                Panel("Active Connections", auth_description, &auth_chart, .activity);

                const storage_description = Vapor.fmtln("{d}", .{3300});
                Panel("Storage Requests", storage_description, &storage_chart, .database);

                const error_description = Vapor.fmtln("{d}", .{132});
                Panel("Error Rate", error_description, &error_chart, .bug);
            });
        });

        Metrics();

        // Count();

        Stack()
            .width(.percent(100))
            .padding(.all(28))
            .height(.percent(100))
            .spacing(8)
            .layout(.x_even_center)
            .pos(.relative)
            .children({
            Box()
                .width(.percent(100))
                .height(.percent(100))
                .direction(.column)
                .spacing(8)
                .children({
                Stack()
                    .width(.percent(100))
                    .height(.percent(100))
                    .layout(.y_even_center)
                    .spacing(16)
                    .children({
                    Stack()
                        .layout(.left_center)
                        .width(.percent(100))
                        .spacing(2)
                        .children({
                        Text("RESPONSE Times by Method")
                            .font(22, 300, Theme.text)
                            .end();
                        response_times_chart.render();
                    });
                    Box()
                        .width(.percent(100))
                        .spacing(32)
                        .children({
                        SlowQueries();
                        // DatabaseDetails();
                    });
                    // Stack()
                    //     .layout(.left_center)
                    //     .width(.percent(100))
                    //     .spacing(2)
                    //     .children({
                    //     Text("HTTP Traffic by Method")
                    //         .font(22, 300, Theme.text)
                    //         .end();
                    //     http_chart.render();
                    // });
                });
            });
        });
        // Box()
        //     .width(.percent(100))
        //     .height(.px(512))
        //     .layout(.center)
        //     .spacing(32)
        //     .children({
        //     DatabaseDetails();
        //     SlowQueries();
        // });
        Vapor.Spacer(64).end();
    });
}
