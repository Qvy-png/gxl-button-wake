obj-m += gxl-wake-test.o
# Keep the ko independent of the tree's stale Module.symvers __stack_chk_guard
# entry (worktree symvers predates the config repair; board kernels do export
# it, but a test probe should carry zero resolution risk).
CFLAGS_gxl-wake-test.o := -fno-stack-protector
