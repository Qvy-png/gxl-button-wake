// SPDX-License-Identifier: GPL-2.0
/*
 * gxl-ao-wake — Amlogic GX (GXLX2) AO button resume key-synthesis driver.
 *
 * Purpose: complete the button-wake user-visible path AFTER the AO firmware
 * has woken the box. The edge that broke suspend is consumed by BL30 while
 * the GIC is dead, so Linux never sees the press. This driver reads the AO
 * exit_reg (0xc810023c) upper nibble after resume and, when it says
 * button-class wake, synthesizes a KEY_POWER down+up pair on its own input
 * device — the vendor gpio_keypad RESUME pattern (gpio_keypad.c compares
 * get_resume_method() against the same pm.h enum).
 *
 * SCOPE CORRECTION 2026-12-13 (docs/bl31-re-findings.md §6,
 * docs/bl30-re-findings.md §10/§15): the previous "arm wake via
 * SMC 0x82000042(reason) at PM_SUSPEND_PREPARE" half is REMOVED — proven
 * invalid: the real 0x42 handler is a STATUS_REG3 bit-8 sticky boolean,
 * NO AP-callable SMC arms any wake source, and the BL30 wake descriptor
 * at 0x1000d600 is never written by anyone (BL30 arms nothing per suspend;
 * RTC/AUTO wake is pure VRTC hardware). The EXP-C AO-intc-mirror
 * contingency is likewise DEAD (BL30 never references 0xc81009880; the
 * CBUS gpio_intc block loses power in suspend).
 *
 * Whether a physical press wakes the box at all is settled by the press
 * round (arm0, EXP-A semantics). If DARK, the remaining button path is the
 * BL30 seqemu blob patch (docs/bl30-re-findings.md §14c/§15 — NEW SCOPE
 * awaiting user). This driver's resume half is needed in BOTH outcomes:
 * whichever way the AO gets armed, the wake edge stays invisible to Linux
 * and the keypress must be synthesized here.
 *
 * RESUME RE-ARM (docs/bl30-re-findings.md §17/§18, added 2026-12-13):
 * BL30 clears the CBUS gpio_intc PIN_SEL mux at EVERY suspend entry
 * (registration fn clears PIN_SEL0 before its own arming; emulator-proven
 * + live-proven on .104 by simulating the exact write), and mainline
 * irq-meson-gpio programs PIN_SEL only at irq-map time with no resume
 * hook — so after any suspend/resume the button is hardware-deaf until
 * reboot. A resume re-arm is mandatory in BOTH press outcomes; this ko
 * route needs no kernel rebuild (upstream alternative: patches/0003).
 * Snapshot the gpio_intc register block at PM_SUSPEND_PREPARE and restore
 * any word BL30 changed at PM_POST_SUSPEND (notifier chain runs before
 * dpm_resume_noirq, same placement as patch 0003).
 *
 * MAPPING NOTE: plain devm_ioremap, NOT devm_ioremap_resource — the AO
 * window 0xc8100000 is partially claimed by aobus pinctrl (mux/gpio/pull
 * sub-ranges visible in /proc/iomem on .104), so a region request would
 * fail probe with EBUSY; the gxl-wake-test ko's plain ioremap of the same
 * windows is the live-proven pattern.
 *
 * DT binding (board DTS):
 *	ao-wake {
 *		compatible = "amlogic,gxl-ao-wake";
 *		reg = <0 0xc8100000 0 0x400>,   (entry 0: exit_reg @0x23c)
 *		      <0 0xc1109880 0 0x10>;    (entry 1 optional: CBUS
 *		 * gpio_intc block — presence enables the resume re-arm)
 *		amlogic,wake-nibbles = <0x44>;  (optional bitmask of exit
 *		 * nibbles treated as button wake; default 0x44 =
 *		 * BIT(2 REMOTE)|BIT(6 POWER_KEY) — the press round pins
 *		 * which one the AO sequencer actually stamps)
 *		linux,keycode = <116>;          (optional, default KEY_POWER)
 *	};
 */

#include <linux/input.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/notifier.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/platform_device.h>
#include <linux/pm.h>
#include <linux/suspend.h>

/* vendor amlogic/pm.h resume-method enum (upper nibble of exit_reg) */
#define WAKE_REMOTE		2
#define WAKE_POWER_KEY		6

/* within the AO ctrl window (reg entry 0) */
#define AO_EXIT_OFF		0x23c	/* upper nibble = resume method */

/* CBUS gpio_intc block (reg entry 1, optional) — mainline irq-meson-gpio
 * register layout: EDGE_POL 0x00, PIN_03_SEL 0x04, PIN_47_SEL 0x08,
 * FILTER_SEL 0x0c.
 */
#define GPIO_INTC_WORDS		4

struct gxl_ao_wake {
	struct device *dev;
	void __iomem *ao_ctrl;
	void __iomem *gpio_intc;	/* NULL = re-arm disabled */
	struct input_dev *input;
	struct notifier_block pm_nb;
	u32 nibble_mask;
	u32 keycode;
	u32 pre_exit;		/* exit nibble snapshot at suspend entry */
	u32 intc_saved[GPIO_INTC_WORDS];
};

static u32 resume_method(const struct gxl_ao_wake *aw)
{
	return readl(aw->ao_ctrl + AO_EXIT_OFF) >> 28;
}

static void gxl_ao_wake_intc_snapshot(struct gxl_ao_wake *aw)
{
	int i;

	for (i = 0; i < GPIO_INTC_WORDS; i++)
		aw->intc_saved[i] = readl(aw->gpio_intc + 4 * i);
}

static void gxl_ao_wake_intc_restore(struct gxl_ao_wake *aw)
{
	int i;

	for (i = 0; i < GPIO_INTC_WORDS; i++) {
		u32 cur = readl(aw->gpio_intc + 4 * i);

		if (cur == aw->intc_saved[i])
			continue;
		writel(aw->intc_saved[i], aw->gpio_intc + 4 * i);
		dev_info(aw->dev, "gpio_intc word[%d]@0x%x: 0x%08x -> 0x%08x (firmware clobber restored)\n",
			 i, 4 * i, cur, aw->intc_saved[i]);
	}
}

static int gxl_ao_wake_pm_notify(struct notifier_block *nb,
				 unsigned long event, void *unused)
{
	struct gxl_ao_wake *aw = container_of(nb, struct gxl_ao_wake, pm_nb);
	u32 method;

	switch (event) {
	case PM_SUSPEND_PREPARE:
		aw->pre_exit = resume_method(aw);
		if (aw->gpio_intc)
			gxl_ao_wake_intc_snapshot(aw);
		break;
	case PM_POST_SUSPEND:
		if (aw->gpio_intc)
			gxl_ao_wake_intc_restore(aw);
		method = resume_method(aw);
		if (aw->nibble_mask & BIT(method)) {
			/* pre_exit == method => the nibble already read this
			 * before suspend entry: log the ambiguity, still
			 * synthesize (vendor semantics). EXP-D forensics
			 * use this line. */
			dev_info(aw->dev, "resumed by button wake method=%u (pre-suspend nibble was %u%s) — synthesizing keycode %u\n",
				 method, aw->pre_exit,
				 aw->pre_exit == method ? ", STALE-AMBIGUOUS" : "",
				 aw->keycode);
			input_report_key(aw->input, aw->keycode, 1);
			input_report_key(aw->input, aw->keycode, 0);
			input_sync(aw->input);
		} else {
			dev_info(aw->dev, "resumed: exit method=%u (not button wake)\n",
				 method);
		}
		break;
	}
	return NOTIFY_DONE;
}

static int gxl_ao_wake_probe(struct platform_device *pdev)
{
	struct gxl_ao_wake *aw;
	struct device_node *np = pdev->dev.of_node;
	struct resource *res;
	int ret;

	aw = devm_kzalloc(&pdev->dev, sizeof(*aw), GFP_KERNEL);
	if (!aw)
		return -ENOMEM;
	aw->dev = &pdev->dev;
	aw->nibble_mask = BIT(WAKE_REMOTE) | BIT(WAKE_POWER_KEY);
	aw->keycode = KEY_POWER;
	of_property_read_u32(np, "amlogic,wake-nibbles", &aw->nibble_mask);
	of_property_read_u32(np, "linux,keycode", &aw->keycode);

	res = platform_get_resource(pdev, IORESOURCE_MEM, 0);
	if (!res)
		return -EINVAL;
	/* Plain devm_ioremap: the AO window is partially claimed by aobus
	 * pinctrl sub-ranges, so devm_ioremap_resource would EBUSY the
	 * probe (see header MAPPING NOTE).
	 */
	aw->ao_ctrl = devm_ioremap(&pdev->dev, res->start, resource_size(res));
	if (!aw->ao_ctrl)
		return -ENOMEM;

	/* Optional entry 1: CBUS gpio_intc block -> resume re-arm enabled */
	res = platform_get_resource(pdev, IORESOURCE_MEM, 1);
	if (res) {
		aw->gpio_intc = devm_ioremap(&pdev->dev, res->start,
					     resource_size(res));
		if (!aw->gpio_intc)
			return -ENOMEM;
	}

	aw->input = devm_input_allocate_device(&pdev->dev);
	if (!aw->input)
		return -ENOMEM;
	aw->input->name = "aml-ao-wake";
	aw->input->id.bustype = BUS_HOST;
	input_set_capability(aw->input, EV_KEY, aw->keycode);
	ret = input_register_device(aw->input);
	if (ret)
		return ret;

	aw->pm_nb.notifier_call = gxl_ao_wake_pm_notify;
	ret = register_pm_notifier(&aw->pm_nb);
	if (ret)
		return ret;

	platform_set_drvdata(pdev, aw);

	dev_info(&pdev->dev, "loaded: wake-nibble mask=0x%x keycode=%u exit=0x%x re-arm=%s\n",
		 aw->nibble_mask, aw->keycode,
		 readl(aw->ao_ctrl + AO_EXIT_OFF),
		 aw->gpio_intc ? "on" : "off");
	if (aw->gpio_intc)
		dev_info(&pdev->dev, "gpio_intc @probe: 0x%08x 0x%08x 0x%08x 0x%08x\n",
			 readl(aw->gpio_intc + 0x0), readl(aw->gpio_intc + 0x4),
			 readl(aw->gpio_intc + 0x8), readl(aw->gpio_intc + 0xc));
	return 0;
}

static void gxl_ao_wake_remove(struct platform_device *pdev)
{
	struct gxl_ao_wake *aw = platform_get_drvdata(pdev);

	unregister_pm_notifier(&aw->pm_nb);
}

static const struct of_device_id gxl_ao_wake_of_match[] = {
	{ .compatible = "amlogic,gxl-ao-wake" },
	{ }
};
MODULE_DEVICE_TABLE(of, gxl_ao_wake_of_match);

static struct platform_driver gxl_ao_wake_driver = {
	.probe = gxl_ao_wake_probe,
	.remove = gxl_ao_wake_remove,
	.driver = {
		.name = "gxl-ao-wake",
		.of_match_table = gxl_ao_wake_of_match,
	},
};
module_platform_driver(gxl_ao_wake_driver);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Amlogic GX AO button resume key synthesis (exit_reg read + KEY_POWER inject)");
