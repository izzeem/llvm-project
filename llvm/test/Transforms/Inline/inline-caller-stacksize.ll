; Check lifetime-aware caller stack-size budgeting during inlining.
; RUN: opt < %s -passes=inline -S | FileCheck --check-prefixes=ALL,UNLIMITED %s
; RUN: opt < %s -passes=inline -S -inline-max-caller-stacksize=450 | FileCheck --check-prefixes=ALL,LIMITED %s
; RUN: opt < %s -passes=inline -S -inline-max-stacksize=450 | FileCheck --check-prefixes=ALL,CALLEE_ONLY %s
; RUN: opt < %s -passes=inline -disable-output -inline-max-caller-stacksize=450 -pass-remarks-missed=inline 2>&1 | FileCheck --check-prefix=REMARK %s

declare void @use(ptr)
declare void @llvm.lifetime.start.p0(ptr nocapture)
declare void @llvm.lifetime.end.p0(ptr nocapture)

define internal i32 @alloc200_a() {
  %buf = alloca [50 x i32], align 16
  call void @use(ptr %buf)
  %v = load i32, ptr %buf, align 4
  ret i32 %v
}

define internal i32 @alloc200_b() {
  %buf = alloca [50 x i32], align 16
  call void @use(ptr %buf)
  %v = load i32, ptr %buf, align 4
  ret i32 %v
}

define internal i32 @alloc200_c() {
  %buf = alloca [50 x i32], align 16
  call void @use(ptr %buf)
  %v = load i32, ptr %buf, align 4
  ret i32 %v
}

define internal i32 @alloc600() {
  %buf = alloca [150 x i32], align 16
  call void @use(ptr %buf)
  %v = load i32, ptr %buf, align 4
  ret i32 %v
}

define internal i32 @alloc300() {
  %buf = alloca [75 x i32], align 16
  call void @use(ptr %buf)
  %v = load i32, ptr %buf, align 4
  ret i32 %v
}

define internal i32 @always_alloc300() alwaysinline {
  %buf = alloca [75 x i32], align 16
  call void @use(ptr %buf)
  %v = load i32, ptr %buf, align 4
  ret i32 %v
}

define internal i32 @zero_stack(i32 %x) {
  %y = add i32 %x, 1
  ret i32 %y
}

; Sequential callees get non-overlapping lifetime.start/end markers when inlined,
; so StackColoring can overlap all three 200B frames into a single 200B slot
; (net growth 0 for the 2nd and 3rd calls).
define i32 @caller_sequential_disjoint() {
; ALL-LABEL: define i32 @caller_sequential_disjoint()
; ALL-NOT: call i32 @alloc200_
  %a = call i32 @alloc200_a()
  %b = call i32 @alloc200_b()
  %c = call i32 @alloc200_c()
  %s1 = add i32 %a, %b
  %s2 = add i32 %s1, %c
  ret i32 %s2
}

; Pre-existing 300B frame in caller (no lifetime markers => always live) +
; 200B callee = 500B > 450B.
define i32 @caller_existing_live_frame() {
; ALL-LABEL: define i32 @caller_existing_live_frame()
; UNLIMITED-NOT: call i32 @alloc200_a
; CALLEE_ONLY-NOT: call i32 @alloc200_a
; LIMITED: call i32 @alloc200_a
; REMARK: 'alloc200_a' not inlined into 'caller_existing_live_frame' because it should never be inlined (cost=never): caller stacksize
; REMARK: 'alloc600' not inlined into 'caller_live_scoped_buf' because it should never be inlined (cost=never): caller stacksize
; REMARK: 'alloc300' not inlined into 'caller_two_disjoint_dead_holes' because it should never be inlined (cost=never): caller stacksize
; REMARK: 'alloc200_a' not inlined into 'caller_loop_backedge_live' because it should never be inlined (cost=never): caller stacksize
; REMARK: 'alloc200_a' not inlined into 'caller_attr_override' because it should never be inlined (cost=never): caller stacksize
  %local = alloca [75 x i32], align 16
  call void @use(ptr %local)
  %a = call i32 @alloc200_a()
  %v = load i32, ptr %local, align 4
  %s = add i32 %a, %v
  ret i32 %s
}

; Caller has an 800B scoped buffer whose lifetime starts AFTER the 600B call
; (e.g., boot init before main IPC loop). Inlining lets StackColoring pack the
; 600B callee into the dead 800B hole (net growth = 0), saving 600B of stack!
; Note callee-only -inline-max-stacksize=450 wrongly blocks this.
define i32 @caller_dead_hole_reused() {
; ALL-LABEL: define i32 @caller_dead_hole_reused()
; UNLIMITED-NOT: call i32 @alloc600
; LIMITED-NOT: call i32 @alloc600
; CALLEE_ONLY: call i32 @alloc600
  %later_buf = alloca [200 x i32], align 16
  %a = call i32 @alloc600()
  call void @llvm.lifetime.start.p0(ptr %later_buf)
  call void @use(ptr %later_buf)
  %v = load i32, ptr %later_buf, align 4
  call void @llvm.lifetime.end.p0(ptr %later_buf)
  %s = add i32 %a, %v
  ret i32 %s
}

; Exact same 800B buffer, but its lifetime IS live across the 600B call:
; DeadHole = 0, Live = 800, 800 + 600 = 1400 > 450 => blocked!
define i32 @caller_live_scoped_buf() {
; ALL-LABEL: define i32 @caller_live_scoped_buf()
; UNLIMITED-NOT: call i32 @alloc600
; CALLEE_ONLY: call i32 @alloc600
; LIMITED: call i32 @alloc600
  %live_buf = alloca [200 x i32], align 16
  call void @llvm.lifetime.start.p0(ptr %live_buf)
  call void @use(ptr %live_buf)
  %a = call i32 @alloc600()
  %v = load i32, ptr %live_buf, align 4
  call void @llvm.lifetime.end.p0(ptr %live_buf)
  %s = add i32 %a, %v
  ret i32 %s
}

; Two mutually-disjoint 200B dead buffers in caller only form a 200B dead hole
; (not 400B!), so a 300B callee + 200B always-live local has NetGrowth = 100
; and EstimatedCallerAfter = 200 + 300 = 500 > 450 => blocked!
define i32 @caller_two_disjoint_dead_holes() {
; ALL-LABEL: define i32 @caller_two_disjoint_dead_holes()
; UNLIMITED-NOT: call i32 @alloc300
; CALLEE_ONLY-NOT: call i32 @alloc300
; LIMITED: call i32 @alloc300
  %always_live = alloca [50 x i32], align 16
  %dead1 = alloca [50 x i32], align 16
  %dead2 = alloca [50 x i32], align 16
  call void @use(ptr %always_live)
  %a = call i32 @alloc300()
  call void @llvm.lifetime.start.p0(ptr %dead1)
  call void @use(ptr %dead1)
  call void @llvm.lifetime.end.p0(ptr %dead1)
  call void @llvm.lifetime.start.p0(ptr %dead2)
  call void @use(ptr %dead2)
  call void @llvm.lifetime.end.p0(ptr %dead2)
  %v = load i32, ptr %always_live, align 4
  %s = add i32 %a, %v
  ret i32 %s
}

; Loop backedge soundness: %loop_buf starts inside the loop and has no
; lifetime.end before the backedge, so under May-liveness it is live at the
; earlier call on subsequent iterations (300 + 200 = 500 > 450 => blocked).
define i32 @caller_loop_backedge_live(i1 %cond) {
; ALL-LABEL: define i32 @caller_loop_backedge_live(
; UNLIMITED-NOT: call i32 @alloc200_a
; CALLEE_ONLY-NOT: call i32 @alloc200_a
; LIMITED: call i32 @alloc200_a
entry:
  %loop_buf = alloca [75 x i32], align 16
  br label %loop

loop:
  %a = call i32 @alloc200_a()
  call void @llvm.lifetime.start.p0(ptr %loop_buf)
  call void @use(ptr %loop_buf)
  br i1 %cond, label %loop, label %exit

exit:
  %v = load i32, ptr %loop_buf, align 4
  call void @llvm.lifetime.end.p0(ptr %loop_buf)
  %s = add i32 %a, %v
  ret i32 %s
}

; Callee allocating 0 stack bytes is still inlined even when caller already
; exceeds the caller stack-size budget (600B > 450B).
define i32 @caller_already_over_budget(i32 %x) {
; ALL-LABEL: define i32 @caller_already_over_budget(
; ALL-NOT: call i32 @zero_stack
  %big = alloca [150 x i32], align 16
  call void @use(ptr %big)
  %z = call i32 @zero_stack(i32 %x)
  %v = load i32, ptr %big, align 4
  %s = add i32 %z, %v
  ret i32 %s
}

; Mandatory alwaysinline adds a scoped 300B frame (disjoint from alloc200_a),
; so alloc200_a fits inside its 300B dead hole (NetGrowth = 0) and is inlined.
define i32 @caller_with_alwaysinline_disjoint() {
; ALL-LABEL: define i32 @caller_with_alwaysinline_disjoint()
; ALL-NOT: call i32 @always_alloc300
; ALL-NOT: call i32 @alloc200_a
  %a = call i32 @always_alloc300()
  %b = call i32 @alloc200_a()
  %s = add i32 %a, %b
  ret i32 %s
}

; Function attribute limits caller stack size to 300B: live 200B + 200B callee
; = 400B > 300B => blocked when CLI option is unset, allowed under CLI=450.
define i32 @caller_attr() #0 {
; ALL-LABEL: define i32 @caller_attr()
; UNLIMITED: call i32 @alloc200_a
; CALLEE_ONLY: call i32 @alloc200_a
; LIMITED-NOT: call i32 @alloc200_a
  %local = alloca [50 x i32], align 16
  call void @use(ptr %local)
  %a = call i32 @alloc200_a()
  %v = load i32, ptr %local, align 4
  %s = add i32 %a, %v
  ret i32 %s
}

; Command-line option overrides a larger function attribute (1000 -> 450).
define i32 @caller_attr_override() #1 {
; ALL-LABEL: define i32 @caller_attr_override()
; UNLIMITED-NOT: call i32 @alloc200_a
; CALLEE_ONLY-NOT: call i32 @alloc200_a
; LIMITED: call i32 @alloc200_a
  %local = alloca [75 x i32], align 16
  call void @use(ptr %local)
  %a = call i32 @alloc200_a()
  %v = load i32, ptr %local, align 4
  %s = add i32 %a, %v
  ret i32 %s
}

attributes #0 = { "inline-max-caller-stacksize"="300" }
attributes #1 = { "inline-max-caller-stacksize"="1000" }
