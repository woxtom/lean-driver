import Driver.Linux.Platform
import Driver.Subsystems.Spi

namespace Driver.Linux.Spi

open Driver.Spi

private def coreName : SpiOp → String
  | .transferByte => "spi_byte_core"

private def abi : String :=
r#"static size_t lean_max_transfer(struct spi_device *spi)
{
	return 256;
}

static int lean_transfer_one(struct spi_controller *ctlr, struct spi_device *spi,
			   struct spi_transfer *transfer)
{
	struct lean_device *d = spi_controller_get_devdata(ctlr);
	const u8 *tx = transfer->tx_buf;
	u8 *rx = transfer->rx_buf;
	unsigned int i;

	if (transfer->len > lean_max_transfer(spi))
		return -EMSGSIZE;
	for (i = 0; i < transfer->len; i++) {
		s64 value = spi_byte_core(d, tx ? tx[i] : 0);

		if (value < 0)
			return value;
		if (rx)
			rx[i] = value;
	}
	return 0;
}

static int lean_register(struct device *dev, struct lean_device *d)
{
	struct spi_controller *ctlr;
	int ret;

	ctlr = devm_spi_alloc_host(dev, 0);
	if (!ctlr)
		return -ENOMEM;

	spi_controller_set_devdata(ctlr, d);
	device_set_node(&ctlr->dev, dev_fwnode(dev));
	ctlr->bus_num = -1;
	ctlr->num_chipselect = 1;
	ctlr->bits_per_word_mask = SPI_BPW_MASK(8);
	ctlr->min_speed_hz = 1000000;
	ctlr->max_speed_hz = 1000000;
	ctlr->max_transfer_size = lean_max_transfer;
	ctlr->transfer_one = lean_transfer_one;
	ret = devm_spi_register_controller(dev, ctlr);
	if (ret)
		return ret;
	dev_set_drvdata(dev, ctlr);
	return 0;
}

"#

def binding (mmioBytes : Nat) (body : SpiOp → Stmt) : Binding where
  driverName := "poll-spi"
  compatible := "lean-demo,poll-spi"
  description := "Lean polling SPI controller prototype"
  mmioBytes := mmioBytes
  callbacks := SpiOp.all.map fun op => ⟨coreName op, ⟨op.argc, none, body op⟩⟩
  extraHeaders := ["linux/spi/spi.h"]
  extraMembers := []
  abiDefinitions := abi
  registration := ["return lean_register(dev, d);"]

end Driver.Linux.Spi
