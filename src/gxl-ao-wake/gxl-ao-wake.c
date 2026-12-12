// SPDX-License-Identifier: GPL-2.0
/*
 * gxl-ao-wake — Amlogic GX(GXLX2) AO button wake-arming driver.
 *
 * Purpose: make a physical button on GPIOAO_7 wake the box from DEEP suspend.
 *
 * Why this driver exists (full evidence: docs/phase1-ao-wake-re.md):
 * - On GX, wake-from-suspend is a BL30 (AO ARC MCU) firmware feature. There is
 *   no AO-side Linux irqchip: the CBUS gpio_intc has IRQCHIP_SKIP_SET_WAKE and
 *   the block loses power in suspend, so the Phase-0 gpio-keys binding is the
 *   AWAKE event path only.
 * - The kernel arms a wake reason by issuing SMC 0x82000042 with the reason
 *   value before suspend (vendor gx_pm.c suspend_reason_store;
 *   POWER_KEY_WAKEUP = 6 per vendor amlogic/pm.h).
 * - The edge that wakes the box is consumed by BL30 while the GIC is dead;
 *   the vendor synthesizes the keypress on resume when
 *   get_resume_method() == POWER_KEY_WAKEUP (gpio_keypad.c). We do the same:
 *   after resume, read exit_reg (0xc810023c) upper nibble and, if it says
 *   power-key, inject a down+up pair on our own input device.
 *
 * Arming policy: the SMC is issued at PM_SUSPEND_PREPARE only when this device
 * is wakeup-armed (device_may_wake — i.e. `echo enabled > .../power/wakeup`,
 * which is the standard kernel convention and what a DT `wakeup-source`
 * property sets at probe). One-shot per suspend; re-armed automatically by
 * the PM core re-running prepare notifiers on every suspend attempt.
 *
 * EXP-C contingency: if the bare SMC does not latch the AO GPIO watch
 * (experiments pending on a live bench), the optional second `reg` entry maps
 * the inferred AO gpio-irq block (0xc81009880) and the driver programs
 * channel 0 for GPIOAO_7 falling-edge before issuing the SMC. Absent the
 * second reg entry (default), no speculative address is ever touched.
 *
 * DT binding (board DTS):
 *	ao-wake {
 *		compatible = "amlogic,gxl-ao-wake";
 *		reg = <0 0xc8100000 0 0x400>;   (exit_reg @0x23c, alarm @0xa8)
 *		(optional 2nd entry: 0xc81009880 len 0x40 = EXP-C arming)
 *		wakeup-source;
 *		amlogic,wake-reason = <6>;      (optional, default 6)
 *		linux,keycode = <116>;         (optional, default KEY_POWER)
 *	};
 */

#include <linux/arm-smccc.h>
#include <linux/input.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/notifier.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/platform_device.h>
#include <linux/pm.h>
#include <linux/pm_wakeup.h>
#include <linux/suspend.h>

#define AML_SMC_SUSPEND_REASON	0x82000042
#define POWER_KEY_WAKEUP	6

/* within the AO ctrl window (reg entry 0) */
#define AO_ALARM_OFF		0x0a8	/* VRTC countdown (shared w/ rtc-meson-vrtc) */
#define AO_EXIT_OFF		0x23c	/* upper nibble = resume method */

/* gpio-irq block layout (mainline irq-meson-gpio.c meson8 semantics),
 * only used when the optional 2nd reg entry is present (EXP-C contingency) */
#define INTC_EDGE_POL		0x00	/* edge BIT(ch), active-low BIT(16+ch) */
#define INTC_PIN_03_SEL		0x04	/* 8-bit mux per channel */
#define WAKE_CHANNEL		0
#define WAKE_PIN_MUX		7	/* gpioAO input 7 == GPIOAO_7 */

struct gxl_ao_wake {
	struct device *dev;
	void __iomem *ao_ctrl;
	void __iomem *ao_intc;		/* NULL unless EXP-C contingency armed */
	struct input_dev *input;
	struct notifier_block pm_nb;
	u32 reason;
	u32 keycode;
	u32 pre_exit;			/* exit nibble snapshot at suspend entry */
};

/*
 * KNOWN GAP vs vendor: gpio_keypad.c calls scpi_clr_wakeup_reason() after
 * synthesizing the key; we cannot — scpi_send_message() is static in the
 * fleet tree (only get_scpi_ops is exported, no raw-command slot), so the
 * SCPI-side reason latch stays set. Consequence is benign for this project
 * (a sticky power-key watch only re-arms what we want armed anyway), but
 * EXP-D must confirm exit_reg is rewritten per wake: if it is stale across
 * wake types, the pre_exit snapshot below is what distinguishes a real
 * button wake from a phantom one.
 */

static u32 resume_method(const struct gxl_ao_wake *aw)
{
	return readl(aw->ao_ctrl + AO_EXIT_OFF) >> 28;
}

static void arm_wake_smc(const struct gxl_ao_wake *aw)
{
	struct arm_smccc_res res;

	if (aw->ao_intc) {
		/* EXP-C contingency: point channel 0 at GPIOAO_7, falling edge */
		writel(WAKE_PIN_MUX, aw->ao_intc + INTC_PIN_03_SEL);
		writel(readl(aw->ao_intc + INTC_EDGE_POL) |
		       BIT(WAKE_CHANNEL) | BIT(16 + WAKE_CHANNEL),
		       aw->ao_intc + INTC_EDGE_POL);
	}

	arm_smccc_smc(AML_SMC_SUSPEND_REASON, aw->reason, 0, 0, 0, 0, 0, 0, &res);
	dev_info(aw->dev, "wake SMC reason=%u -> a0=%lu (0=accepted)\n",
		 aw->reason, res.a0);
}

static int gxl_ao_wake_pm_notify(struct notifier_block *nb,
				 unsigned long event, void *unused)
{
	struct gxl_ao_wake *aw = container_of(nb, struct gxl_ao_wake, pm_nb);

	switch (event) {
	case PM_SUSPEND_PREPARE:
		if (device_may_wakeup(aw->dev)) {
			aw->pre_exit = resume_method(aw);
			arm_wake_smc(aw);
		}
		break;
	case PM_POST_SUSPEND:
		if (!device_may_wakeup(aw->dev))
			break;
		if (resume_method(aw) == aw->reason) {
			/* pre_exit == reason => nibble already read this before
			 * suspend entry: log the ambiguity, still synthesize
			 * (vendor semantics); EXP-D forensics use this line. */
			dev_info(aw->dev, "resumed by power key (pre-suspend nibble was %u%s) — synthesizing keycode %u\n",
				 aw->pre_exit,
				 aw->pre_exit == aw->reason ? ", STALE-AMBIGUOUS" : "",
				 aw->keycode);
			input_report_key(aw->input, aw->keycode, 1);
			input_report_key(aw->input, aw->keycode, 0);
			input_sync(aw->input);
		} else {
			dev_info(aw->dev, "resumed: exit method=%u (not power-key wake)\n",
				 resume_method(aw));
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
	aw->reason = POWER_KEY_WAKEUP;
	aw->keycode = KEY_POWER;
	of_property_read_u32(np, "amlogic,wake-reason", &aw->reason);
	of_property_read_u32(np, "linux,keycode", &aw->keycode);

	res = platform_get_resource(pdev, IORESOURCE_MEM, 0);
	aw->ao_ctrl = devm_ioremap_resource(&pdev->dev, res);
	if (IS_ERR(aw->ao_ctrl))
		return PTR_ERR(aw->ao_ctrl);

	/* optional 2nd reg entry: inferred AO gpio-irq block (EXP-C) */
	res = platform_get_resource(pdev, IORESOURCE_MEM, 1);
	if (res) {
		aw->ao_intc = devm_ioremap_resource(&pdev->dev, res);
		if (IS_ERR(aw->ao_intc))
			return PTR_ERR(aw->ao_intc);
		dev_info(&pdev->dev, "AO-intc contingency arming enabled @ %pa\n",
			 &res->start);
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
	device_init_wakeup(&pdev->dev, of_property_read_bool(np, "wakeup-source"));

	dev_info(&pdev->dev, "loaded: reason=%u keycode=%u wakeup=%s exit=0x%x\n",
		 aw->reason, aw->keycode,
		 device_may_wakeup(&pdev->dev) ? "armed" : "off",
		 readl(aw->ao_ctrl + AO_EXIT_OFF));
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
MODULE_DESCRIPTION("Amlogic GX AO button wake-arming (BL30 SMC + resume key synthesis)");
