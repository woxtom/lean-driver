import Driver.Linux.Platform
import Driver.Subsystems.Wdt

namespace Driver.Linux.Wdt

open Driver.Wdt

private def coreName : WdtOp → String
  | .start => "start_core"
  | .stop => "stop_core"
  | .ping => "ping_core"
  | .setTimeout => "timeout_core"

private def abi : String :=
r#"static int lean_start(struct watchdog_device *wdd)
{
	struct lean_device *d = watchdog_get_drvdata(wdd);

	return start_core(d, wdd->timeout, d->half_rate);
}

static int lean_stop(struct watchdog_device *wdd)
{
	return stop_core(watchdog_get_drvdata(wdd));
}

static int lean_ping(struct watchdog_device *wdd)
{
	return ping_core(watchdog_get_drvdata(wdd));
}

static int lean_set_timeout(struct watchdog_device *wdd, unsigned int seconds)
{
	struct lean_device *d = watchdog_get_drvdata(wdd);
	int ret = timeout_core(d, seconds, d->half_rate);

	if (!ret)
		wdd->timeout = seconds;
	return ret;
}

static const struct watchdog_info lean_info = {
	.identity = "Lean SBSA watchdog",
	.options = WDIOF_SETTIMEOUT | WDIOF_KEEPALIVEPING | WDIOF_MAGICCLOSE,
};

static const struct watchdog_ops lean_ops = {
	.owner = THIS_MODULE,
	.start = lean_start,
	.stop = lean_stop,
	.ping = lean_ping,
	.set_timeout = lean_set_timeout,
};

static int lean_register(struct device *dev, struct lean_device *d)
{
	d->half_rate = arch_timer_get_rate() / 2U;
	if (!d->half_rate)
		return -EINVAL;

	d->wdd.parent = dev;
	d->wdd.info = &lean_info;
	d->wdd.ops = &lean_ops;
	d->wdd.min_timeout = 1;
	d->wdd.max_timeout = U32_MAX / d->half_rate;
	d->wdd.timeout = min(10U, d->wdd.max_timeout);
	watchdog_set_drvdata(&d->wdd, d);
	watchdog_stop_on_unregister(&d->wdd);
	return devm_watchdog_register_device(dev, &d->wdd);
}

"#

def binding (mmioBytes : Nat) (body : WdtOp → Stmt) : Binding where
  driverName := "sbsa-wdt"
  compatible := "lean-demo,sbsa-wdt"
  description := "Lean SBSA watchdog on QEMU virt"
  mmioBytes := mmioBytes
  callbacks := WdtOp.all.map fun op => ⟨coreName op, ⟨op.argc, none, body op⟩⟩
  extraHeaders := ["linux/watchdog.h", "clocksource/arm_arch_timer.h"]
  extraMembers := ["struct watchdog_device wdd;", "u32 half_rate;"]
  abiDefinitions := abi
  registration := ["return lean_register(dev, d);"]

end Driver.Linux.Wdt
