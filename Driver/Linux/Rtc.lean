import Driver.Linux.Platform
import Driver.Subsystems.Rtc

namespace Driver.Linux.Rtc

open Driver.Rtc

private def coreName : RtcOp → String
  | .readTime => "read_time_core"
  | .setTime => "set_time_core"

private def abi : String :=
r#"static int lean_read_time(struct device *dev, struct rtc_time *tm)
{
	s64 seconds = read_time_core(dev_get_drvdata(dev));

	if (seconds < 0)
		return seconds;
	rtc_time64_to_tm(seconds, tm);
	return 0;
}

static int lean_set_time(struct device *dev, struct rtc_time *tm)
{
	time64_t seconds = rtc_tm_to_time64(tm);

	if (seconds < 0 || seconds > U32_MAX)
		return -ERANGE;
	return set_time_core(dev_get_drvdata(dev), seconds);
}

static const struct rtc_class_ops lean_ops = {
	.read_time = lean_read_time,
	.set_time = lean_set_time,
};

static int lean_register(struct device *dev, struct lean_device *d)
{
	struct rtc_device *rtc;

	rtc = devm_rtc_allocate_device(dev);
	if (IS_ERR(rtc))
		return PTR_ERR(rtc);

	dev_set_drvdata(dev, d);
	rtc->ops = &lean_ops;
	rtc->range_max = U32_MAX;
	return devm_rtc_register_device(rtc);
}

"#

def binding (mmioBytes : Nat) (body : RtcOp → Stmt) : Binding where
  driverName := "pl031-rtc"
  compatible := "lean-demo,pl031-rtc"
  description := "Lean PL031 RTC"
  mmioBytes := mmioBytes
  callbacks := RtcOp.all.map fun op => ⟨coreName op, ⟨op.argc, none, body op⟩⟩
  extraHeaders := ["linux/rtc.h"]
  extraMembers := []
  abiDefinitions := abi
  registration := ["return lean_register(dev, d);"]

-- The environment may advance the counter between callbacks.

end Driver.Linux.Rtc
