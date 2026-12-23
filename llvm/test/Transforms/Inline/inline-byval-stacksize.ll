; Check that non-readonly byval parameter copies are counted toward callee
; stack allocation size for inline-max-stacksize and
; recursive-inline-max-stacksize, while readonly byval copies are not.
; RUN: opt < %s -passes=inline -S | FileCheck --check-prefixes=ALL,UNLIMITED %s
; RUN: opt < %s -passes=inline -S -inline-max-stacksize=256 | FileCheck --check-prefixes=ALL,LIMITED %s
; RUN: opt < %s -passes=inline -S -recursive-inline-max-stacksize=256 | FileCheck --check-prefixes=ALL,RECUR_LIMITED %s

declare void @mutate(ptr)

define internal i32 @byval_mut(ptr byval([65 x i32]) align 4 %p) {
  call void @mutate(ptr %p)
  %v = load i32, ptr %p, align 4
  ret i32 %v
}

define internal i32 @byval_readonly(ptr byval([65 x i32]) align 4 %p) memory(read) {
  %v = load i32, ptr %p, align 4
  ret i32 %v
}

define i32 @caller_mut(ptr %p) {
; ALL-LABEL: define i32 @caller_mut(
; UNLIMITED-NOT: call i32 @byval_mut
; RECUR_LIMITED-NOT: call i32 @byval_mut
; LIMITED: call i32 @byval_mut
  %v = call i32 @byval_mut(ptr byval([65 x i32]) align 4 %p)
  ret i32 %v
}

; Readonly callee can elide the byval temporary alloca, so it stays inlinable.
define i32 @caller_readonly(ptr %p) {
; ALL-LABEL: define i32 @caller_readonly(
; ALL-NOT: call i32 @byval_readonly
  %v = call i32 @byval_readonly(ptr byval([65 x i32]) align 4 %p)
  ret i32 %v
}

define i32 @recursive_caller_mut(ptr %p, i1 %c) {
; ALL-LABEL: define i32 @recursive_caller_mut(
; UNLIMITED-NOT: call i32 @byval_mut
; LIMITED: call i32 @byval_mut
; RECUR_LIMITED: call i32 @byval_mut
  %v = call i32 @byval_mut(ptr byval([65 x i32]) align 4 %p)
  br i1 %c, label %rec, label %done
rec:
  %r = call i32 @recursive_caller_mut(ptr %p, i1 false)
  %s = add i32 %v, %r
  ret i32 %s
done:
  ret i32 %v
