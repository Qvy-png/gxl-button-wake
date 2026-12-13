// SPDX-License-Identifier: GPL-2.0
/*
 * gxl-wake-test — EXP-B/C/D probe module for GXLX2 button-wake work.
 *
 * Zero auto-behaviour: nothing is armed or poked at init. Every action is an
 * explicit sysfs write, so loading the module on a live bench is inert.
 *
 * Background (docs/phase1-ao-wake-re.md):
 * - Deep-suspend wake on GX is a BL30 (AO ARC MCU) firmware feature.
 *   The kernel arms a wake reason via SMC 0x82000042(reason) before suspend
 *   (vendor gx_pm.c suspend_reason_store). POWER_KEY_WAKEUP = 6.
 * - After ANY wake, BL30 records the resume method in the upper nibble of
 *   exit_reg (0xc810023c). debug_reg (0xc81000a8) = VRTC suspend timer.
 * - Whether the AO-side gpio-intc block exists at 0xc81009880 (CBUS mirror
 *   inference) is what EXP-C settles: peek/poke primitives below.
 *
 * Register layout of the gpio-irq block (from mainline irq-meson-gpio.c,
 * meson8/gxl params): EDGE_POL 0x00 (edge bit = BIT(ch), active-low bit =
 * BIT(16+ch); both set = falling edge), PIN_03_SEL 0x04 / PIN_47_SEL 0x08
 * (8-bit mux per channel; GPIOAO_7 = input 7), FILTER_SEL 0x0c.
 *
 * RISK NOTE: ao_peek/ao_poke touch 0xc81009880 which has never been read on
 * this silicon. If the region is secure-trapped the read raises SError and
 * hard-hangs the board (power cycle required). Only use on a bench board.
 */

#include <linux/arm-smccc.h>
#include <linux/io.h>
#include <linux/kernel.h>
#include <linux/kobject.h>
#include <linux/module.h>
#include <linux/notifier.h>
#include <linux/pm.h>
#include <linux/sysfs.h>
#include <linux/suspend.h>

#define AML_SMC_SUSPEND_REASON	0x82000042

#define AO_CTRL_PHYS		0xc8100000
#define AO_CTRL_SIZE		0x400	/* covers debug_reg 0xa8 + exit_reg 0x23c */
#define AO_DEBUG_OFF		0x0a8
#define AO_EXIT_OFF		0x23c

#define AO_INTC_PHYS		0xc81009880	/* INFERRED — EXP-C */
#define AO_INTC_SIZE		0x40

/* vendor amlogic/pm.h resume-reason enum — full nibble map
 * (docs/vendor-vrtc-alarm-re.md Finding 2). NOTE: an RTC-alarm wake may
 * report AUTO(7) rather than RTC(3): EXP-D verdict accepts {3,7} as
 * alarm-wake, 6 as button-wake.
 */
static const char *reason_name(u32 r)
{
	switch (r) {
	case 0:  return "UNDEFINED";
	case 1:  return "CHARGING";
	case 2:  return "REMOTE";
	case 3:  return "RTC";
	case 4:  return "BT";
	case 5:  return "WIFI";
	case 6:  return "POWER_KEY";
	case 7:  return "AUTO(time_out)";
	case 8:  return "CEC";
	case 9:  return "REMOTE_CUS";
	case 10: return "ETH_PHY";
	default: return "other";
	}
}

static void __iomem *ao_ctrl;
static void __iomem *ao_intc;
static struct kobject *kobj;

static u32 exit_reg_raw(void)
{
	return readl(ao_ctrl + AO_EXIT_OFF);
}

/* ---- EXP-B: wake-reason arming SMC ---- */

/*
 * Field evidence shows BL30 processing the wake reason at suspend entry
 * ("process command 00000006" printed before "bl30 enter suspend!"), so an
 * early standalone SMC may not latch. `arm` therefore does BOTH: issue the
 * SMC immediately AND store the reason so the PM notifier re-issues it at
 * PM_SUSPEND_PREPARE. `disarm` clears the stored reason.
 */
static DEFINE_MUTEX(arm_lock);
static unsigned long armed_reason;

static void issue_arm(unsigned long reason)
{
	struct arm_smccc_res res;

	arm_smccc_smc(AML_SMC_SUSPEND_REASON, reason, 0, 0, 0, 0, 0, 0, &res);
	pr_info("smc %x(%lu=%s) -> a0=%lu a1=%lu (0=accepted)\n",
		AML_SMC_SUSPEND_REASON, reason, reason_name(reason),
		res.a0, res.a1);
}

static ssize_t arm_store(struct kobject *k, struct kobj_attribute *a,
			 const char *buf, size_t len)
{
	unsigned long reason;

	if (kstrtoul(buf, 0, &reason))
		return -EINVAL;

	mutex_lock(&arm_lock);
	armed_reason = reason;
	mutex_unlock(&arm_lock);
	issue_arm(reason);
	return len;
}
static struct kobj_attribute arm_attr = __ATTR_WO(arm);

static ssize_t disarm_store(struct kobject *k, struct kobj_attribute *a,
			    const char *buf, size_t len)
{
	mutex_lock(&arm_lock);
	armed_reason = 0;
	mutex_unlock(&arm_lock);
	pr_info("disarmed\n");
	return len;
}
static struct kobj_attribute disarm_attr = __ATTR_WO(disarm);

/* ---- EXP-D: resume forensics ---- */

static ssize_t exit_show(struct kobject *k, struct kobj_attribute *a, char *buf)
{
	u32 raw = exit_reg_raw();

	return sysfs_emit(buf, "0x%08x resume_method=%u (%s)\n",
			  raw, raw >> 28, reason_name(raw >> 28));
}
static struct kobj_attribute exit_attr = __ATTR_RO(exit);

/*
 * debug_reg (0xc81000a8) is NOT just a readback: the vendor gx_pm.c exposes it
 * as a WRITABLE `time_out` sysfs knob (writel(time_out, debug_reg)) — the BL30
 * suspend timeout. Prime suspect for the fleet's "<=8s alarms fire, longer
 * don't" ceiling. Read AND write it in EXP-E.
 */
static ssize_t debug_show(struct kobject *k, struct kobj_attribute *a, char *buf)
{
	return sysfs_emit(buf, "0x%08x\n", readl(ao_ctrl + AO_DEBUG_OFF));
}
static ssize_t debug_store(struct kobject *k, struct kobj_attribute *a,
			   const char *buf, size_t len)
{
	unsigned long val;

	if (kstrtoul(buf, 0, &val))
		return -EINVAL;
	writel(val, ao_ctrl + AO_DEBUG_OFF);
	pr_info("debug_reg(time_out?) <= 0x%08lx readback 0x%08x\n", val,
		readl(ao_ctrl + AO_DEBUG_OFF));
	return len;
}
static struct kobj_attribute debug_attr = __ATTR(debug, 0600, debug_show, debug_store);

/* ---- EXP-C: raw AO-intc peek/poke (dmesg output) ---- */

static ssize_t ao_peek_store(struct kobject *k, struct kobj_attribute *a,
			     const char *buf, size_t len)
{
	unsigned long off;

	if (kstrtoul(buf, 0, &off) || off >= AO_INTC_SIZE)
		return -EINVAL;
	pr_info("ao_intc[0x%02lx] = 0x%08x\n", off,
		readl(ao_intc + off));
	return len;
}
static struct kobj_attribute ao_peek_attr = __ATTR_WO(ao_peek);

static ssize_t ao_poke_store(struct kobject *k, struct kobj_attribute *a,
			     const char *buf, size_t len)
{
	unsigned long off, val;
	const char *p = buf;

	if (kstrtoul(p, 0, &off))
		return -EINVAL;
	p = strchr(p, ' ');
	if (!p || kstrtoul(p + 1, 0, &val) || off >= AO_INTC_SIZE)
		return -EINVAL;
	writel(val, ao_intc + off);
	pr_info("ao_intc[0x%02lx] <= 0x%08lx readback 0x%08x\n", off, val,
		readl(ao_intc + off));
	return len;
}
static struct kobj_attribute ao_poke_attr = __ATTR_WO(ao_poke);

/*
 * Generic physical-address peek — added 2026-12-13 for the BL30 secmon probe.
 * The live fleet DT reserves 2 MiB at 0x10000000 as "secmon@10000000"
 * (meson-gx.dtsi reserved-memory) — the BL31-side DRAM window. Reading it is
 * harmless (plain DRAM, only page-allocator-excluded by the reservation).
 * Usage: echo "0x10000000 64" > peek   (phys, word-count <= 128; dmesg out)
 * Discriminator: if the first words match bl30.bin's vector table
 * (0x10008400 0x100001b9 ...) the window mirrors AO IRAM; otherwise it is
 * BL31 DRAM (mailbox/heap) — either answer is informative.
 */
static ssize_t peek_store(struct kobject *k, struct kobj_attribute *a,
			  const char *buf, size_t len)
{
	unsigned long phys, count, i;
	void __iomem *m;

	/* kstrtoul rejects trailing text — two-arg line needs sscanf */
	if (sscanf(buf, "%lx %lu", &phys, &count) != 2 || !count || count > 128)
		return -EINVAL;

	m = ioremap(phys & ~0x3UL, count * 4);
	if (!m)
		return -ENOMEM;
	pr_info("peek 0x%08lx x%lu:\n", phys, count);
	for (i = 0; i < count; i += 8) {
		unsigned long j, end = min(i + 8UL, count);
		char line[8 * 12 + 1];
		char *q = line;

		for (j = i; j < end; j++)
			q += sprintf(q, " %08x", readl(m + j * 4));
		*q = '\0';
		pr_info("  +%04lx:%s\n", i * 4, line);
	}
	iounmap(m);
	return len;
}
/*
 * poke — generic 32-bit register write + readback, added 2026-12-13 05:4x.
 * Symmetric counterpart of `peek`; needed because the ir_arm EDGE_POL
 * write silently did not land on .104 and we must discriminate
 * "block rejects writes" from "these bits are special".
 * Usage: echo "<phys> <value>" > poke   (pr_info prints readback)
 */
static ssize_t poke_store(struct kobject *k, struct kobj_attribute *a,
			  const char *buf, size_t len)
{
	unsigned long phys, val;
	void __iomem *m;

	if (sscanf(buf, "%lx %lx", &phys, &val) != 2)
		return -EINVAL;
	phys &= ~3UL;	/* align down, like peek */
	m = ioremap(phys, 4);
	if (!m)
		return -ENOMEM;
	writel(val, m);
	pr_info("poke 0x%08lx <= 0x%08lx readback 0x%08x\n",
		phys, val, readl(m));
	iounmap(m);
	return len;
}
static struct kobj_attribute poke_attr = __ATTR_WO(poke);

static struct kobj_attribute peek_attr = __ATTR_WO(peek);

/*
 * ir_arm — EXP-B' (SMC reason=2 REMOTE) pre-arm, added 2026-12-13 05:0x.
 * BL30 RE (docs/bl30-re-findings.md §7/§8): REMOTE(2) <-> AO NVIC IRQ9 <->
 * CBUS gpio_intc channel 1 (arm fn 0x4fb4: ch = irq-8, mode2 writes
 * EDGE_POL bit ch | bit ch+8 at 0xc1109880 = edge mode + BOTH-EDGE bit
 * per vendor map — wake on any edge; and ORs (pin+10) into PIN_SEL +
 * 7<<(4*ch) into +0xc filter). CORRECTION 2026-12-13 05:4x: BL30 DOES
 * write PIN_SEL (computed `subs r2,#8` evaded the earlier literal xref).
 * LIVE FACT (.104): mainline irq-meson-gpio allocated the button to
 * CHANNEL 1 (PIN_SEL0=0x73a ch1=7, EDGE_POL=0x20002 = BIT(1)|BIT(17)
 * edge+falling) — same channel BL30 arms for REMOTE, so ir_arm is
 * idempotent for the mux but its EDGE_POL both-edge write did NOT land
 * (see poke tests). Usage: echo 1 > ir_arm, then `echo 2 > arm` (SMC),
 * then suspend. Verdict nibble 2 = REMOTE wake.
 */
#define CBUS_INTC_BASE		0xc1109880UL
#define CBUS_EDGE_POL		0x00
#define CBUS_PIN_SEL_BANK0	0x04
#define IR_WAKE_CH		1
#define IR_WAKE_INPUT		7

static ssize_t ir_arm_store(struct kobject *k, struct kobj_attribute *a,
			    const char *buf, size_t len)
{
	unsigned long on;
	void __iomem *base;
	u32 pol, sel, npol, nsel;

	if (kstrtoul(buf, 0, &on) || on != 1)
		return -EINVAL;

	base = ioremap(CBUS_INTC_BASE, 8);
	if (!base)
		return -ENOMEM;

	pol = readl(base + CBUS_EDGE_POL);
	sel = readl(base + CBUS_PIN_SEL_BANK0);
	/* PIN_SEL: 8 bits per channel (mainline REG_PIN_SEL_SHIFT) */
	nsel = (sel & ~(0xFF << (IR_WAKE_CH * 8))) |
	       (IR_WAKE_INPUT << (IR_WAKE_CH * 8));
	/* EDGE_POL: unlock BIT(31), edge BIT(ch), falling BIT(ch+8) */
	npol = pol | BIT(31) | BIT(IR_WAKE_CH) | BIT(IR_WAKE_CH + 8);
	writel(nsel, base + CBUS_PIN_SEL_BANK0);
	writel(npol, base + CBUS_EDGE_POL);
	pr_info("ir_arm: pin_sel0 0x%08x->0x%08x edge_pol 0x%08x->0x%08x (ch%d<-input%d falling)\n",
		sel, readl(base + CBUS_PIN_SEL_BANK0),
		pol, readl(base + CBUS_EDGE_POL), IR_WAKE_CH, IR_WAKE_INPUT);
	iounmap(base);
	return len;
}
static struct kobj_attribute ir_arm_attr = __ATTR_WO(ir_arm);

/*
 * EXP-C convenience: arm AO channel 0 for GPIOAO_7 falling edge using the
 * meson8 register semantics (PIN_03_SEL ch0 byte = 7, EDGE_POL bit0|bit16).
 * Only meaningful if the peek/poke write-readback already proved the block.
 */
static ssize_t ao_arm_store(struct kobject *k, struct kobj_attribute *a,
			    const char *buf, size_t len)
{
	u32 v;

	writel(0x00000007, ao_intc + 0x04);	/* PIN_03_SEL: ch0 <- input 7 */
	v = readl(ao_intc + 0x00);
	writel(v | BIT(0) | BIT(16), ao_intc + 0x00); /* ch0 edge+low = falling */
	pr_info("ao_arm: EDGE_POL 0x%08x PIN_03_SEL 0x%08x\n",
		readl(ao_intc + 0x00), readl(ao_intc + 0x04));
	return len;
}
static struct kobj_attribute ao_arm_attr = __ATTR_WO(ao_arm);

/* ---- automatic forensics on every resume ---- */

static int wake_test_pm_notify(struct notifier_block *nb,
			       unsigned long event, void *unused)
{
	switch (event) {
	case PM_SUSPEND_PREPARE:
		/* re-issue at the last moment before CPUs go down */
		mutex_lock(&arm_lock);
		if (armed_reason)
			issue_arm(armed_reason);
		mutex_unlock(&arm_lock);
		break;
	case PM_POST_SUSPEND:
		pr_info("resumed: exit_reg=0x%08x method=%u (%s)\n",
			exit_reg_raw(), exit_reg_raw() >> 28,
			reason_name(exit_reg_raw() >> 28));
		mutex_lock(&arm_lock);
		armed_reason = 0;	/* one-shot: valid for one suspend */
		mutex_unlock(&arm_lock);
		break;
	}
	return NOTIFY_DONE;
}

static struct notifier_block wake_test_pm_nb = {
	.notifier_call = wake_test_pm_notify,
};

static struct attribute *wake_test_attrs[] = {
	&arm_attr.attr,
	&disarm_attr.attr,
	&exit_attr.attr,
	&debug_attr.attr,
	&ao_peek_attr.attr,
	&ao_poke_attr.attr,
	&ao_arm_attr.attr,
	&peek_attr.attr,
	&poke_attr.attr,
	&ir_arm_attr.attr,
	NULL,
};
ATTRIBUTE_GROUPS(wake_test);

static int __init wake_test_init(void)
{
	int ret;

	ao_ctrl = ioremap(AO_CTRL_PHYS, AO_CTRL_SIZE);
	if (!ao_ctrl)
		return -ENOMEM;

	ao_intc = ioremap(AO_INTC_PHYS, AO_INTC_SIZE);
	if (!ao_intc) {
		iounmap(ao_ctrl);
		return -ENOMEM;
	}

	kobj = kobject_create_and_add("gxl_wake", kernel_kobj);
	if (!kobj) {
		iounmap(ao_intc);
		iounmap(ao_ctrl);
		return -ENOMEM;
	}

	ret = sysfs_create_groups(kobj, wake_test_groups);
	if (ret) {
		kobject_put(kobj);
		iounmap(ao_intc);
		iounmap(ao_ctrl);
		return ret;
	}

	register_pm_notifier(&wake_test_pm_nb);
	pr_info("loaded (inert; exit_reg=0x%08x method=%u)\n",
		exit_reg_raw(), exit_reg_raw() >> 28);
	return 0;
}

static void __exit wake_test_exit(void)
{
	unregister_pm_notifier(&wake_test_pm_nb);
	sysfs_remove_groups(kobj, wake_test_groups);
	kobject_put(kobj);
	iounmap(ao_intc);
	iounmap(ao_ctrl);
}

module_init(wake_test_init);
module_exit(wake_test_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("GXLX2 BL30 wake-path probe (EXP-B/C/D)");
