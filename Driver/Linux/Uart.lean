import Driver.Linux.Platform
import Driver.Subsystems.Uart

namespace Driver.Linux.Uart

open Driver.Uart

private def coreName : UartOp → String
  | .transmit => "uart_tx_core"
  | .receive => "uart_rx_core"
  | .txEmpty => "uart_empty_core"
  | .startup => "uart_start_core"
  | .shutdown => "uart_stop_core"

private def abi : String :=
r#"static struct uart_driver lean_uart_driver = {
	.owner = THIS_MODULE,
	.driver_name = "pl011-uart",
	.dev_name = "ttyLEAN",
	.nr = 1,
};
static DEFINE_MUTEX(lean_uart_registration);

static struct lean_device *port_data(struct uart_port *port)
{
	return container_of(port, struct lean_device, port);
}

static void drain_tx(struct uart_port *port)
{
	struct lean_device *d = port_data(port);
	struct tty_port *tty = &port->state->port;
	unsigned char byte;
	unsigned int count;

	if (port->x_char) {
		if (uart_tx_core(d, port->x_char))
			return;
		port->icount.tx++;
		port->x_char = 0;
	}
	if (uart_tx_stopped(port))
		return;
	for (count = 0; count < port->fifosize; count++) {
		if (!kfifo_peek(&tty->xmit_fifo, &byte) || uart_tx_core(d, byte))
			break;
		uart_xmit_advance(port, 1);
	}
	if (kfifo_len(&tty->xmit_fifo) < WAKEUP_CHARS)
		uart_write_wakeup(port);
}

static void lean_uart_poll(struct timer_list *timer)
{
	struct lean_device *d = timer_container_of(d, timer, poll);
	struct uart_port *port = &d->port;
	unsigned long flags;
	unsigned int i;
	bool push = false;

	uart_port_lock_irqsave(port, &flags);
	for (i = 0; d->rx && i < port->fifosize; i++) {
		s64 byte = uart_rx_core(d);

		if (byte < 0)
			break;
		port->icount.rx++;
		tty_insert_flip_char(&port->state->port, byte, TTY_NORMAL);
		push = true;
	}
	if (d->tx)
		drain_tx(port);
	if (d->running)
		mod_timer(&d->poll, jiffies + 1);
	uart_port_unlock_irqrestore(port, flags);
	if (push)
		tty_flip_buffer_push(&port->state->port);
}

static unsigned int lean_tx_empty(struct uart_port *port)
{
	return uart_empty_core(port_data(port)) ? TIOCSER_TEMT : 0;
}

static void lean_start_tx(struct uart_port *port)
{
	port_data(port)->tx = true;
	drain_tx(port);
}

static void lean_stop_tx(struct uart_port *port)
{
	port_data(port)->tx = false;
}

static void lean_start_rx(struct uart_port *port)
{
	port_data(port)->rx = true;
}

static void lean_stop_rx(struct uart_port *port)
{
	port_data(port)->rx = false;
}

static unsigned int lean_get_mctrl(struct uart_port *port)
{
	return TIOCM_CAR | TIOCM_DSR | TIOCM_CTS;
}

static void lean_set_mctrl(struct uart_port *port, unsigned int value)
{
}

static int lean_startup(struct uart_port *port)
{
	struct lean_device *d = port_data(port);
	unsigned long flags;
	int ret = uart_start_core(d);

	if (ret)
		return ret;
	uart_port_lock_irqsave(port, &flags);
	d->running = true;
	d->rx = true;
	d->tx = false;
	mod_timer(&d->poll, jiffies + 1);
	uart_port_unlock_irqrestore(port, flags);
	return 0;
}

static void lean_shutdown(struct uart_port *port)
{
	struct lean_device *d = port_data(port);
	unsigned long flags;

	uart_port_lock_irqsave(port, &flags);
	d->running = false;
	d->rx = false;
	d->tx = false;
	uart_port_unlock_irqrestore(port, flags);
	timer_delete_sync(&d->poll);
	uart_stop_core(d);
}

static void lean_set_termios(struct uart_port *port, struct ktermios *termios,
			   const struct ktermios *old)
{
	termios->c_cflag &= ~(CSIZE | CSTOPB | PARENB | CRTSCTS);
	termios->c_cflag |= CS8;
	tty_termios_encode_baud_rate(termios, 115200, 115200);
	uart_update_timeout(port, termios->c_cflag, 115200);
}

static const char *lean_port_type(struct uart_port *port)
{
	return "Lean PL011";
}

static void lean_release_port(struct uart_port *port)
{
}

static const struct uart_ops lean_uart_ops = {
	.tx_empty = lean_tx_empty,
	.set_mctrl = lean_set_mctrl,
	.get_mctrl = lean_get_mctrl,
	.start_tx = lean_start_tx,
	.stop_tx = lean_stop_tx,
	.start_rx = lean_start_rx,
	.stop_rx = lean_stop_rx,
	.startup = lean_startup,
	.shutdown = lean_shutdown,
	.set_termios = lean_set_termios,
	.type = lean_port_type,
	.release_port = lean_release_port,
};

static void lean_unregister_uart(void *unused)
{
	mutex_lock(&lean_uart_registration);
	uart_unregister_driver(&lean_uart_driver);
	mutex_unlock(&lean_uart_registration);
}

static void lean_remove_uart_port(void *port)
{
	uart_remove_one_port(&lean_uart_driver, port);
}

static int lean_register(struct device *dev, struct lean_device *d,
			struct resource *res)
{
	struct uart_port *port = &d->port;
	int ret;

	mutex_lock(&lean_uart_registration);
	ret = lean_uart_driver.state ? -EBUSY : uart_register_driver(&lean_uart_driver);
	mutex_unlock(&lean_uart_registration);
	if (ret)
		return ret;
	ret = devm_add_action_or_reset(dev, lean_unregister_uart, NULL);
	if (ret)
		return ret;

	timer_setup(&d->poll, lean_uart_poll, 0);
	port->dev = dev;
	port->line = 0;
	port->type = PORT_AMBA;
	port->iotype = UPIO_MEM32;
	port->membase = d->base;
	port->mapbase = res->start;
	port->mapsize = resource_size(res);
	port->uartclk = 24000000;
	port->fifosize = 16;
	port->flags = UPF_FIXED_PORT | UPF_FIXED_TYPE;
	port->ops = &lean_uart_ops;
	ret = uart_add_one_port(&lean_uart_driver, port);
	if (ret)
		return ret;
	return devm_add_action_or_reset(dev, lean_remove_uart_port, port);
}

"#

def binding (mmioBytes : Nat) (body : UartOp → Stmt) : Binding where
  driverName := "pl011-uart"
  compatible := "lean-demo,pl011-uart"
  description := "Lean PL011 polled loopback UART"
  mmioBytes := mmioBytes
  callbacks := UartOp.all.map fun op => ⟨coreName op, ⟨op.argc, none, body op⟩⟩
  extraHeaders := ["linux/mutex.h", "linux/serial_core.h", "linux/timer.h", "linux/tty_flip.h"]
  extraMembers := ["struct uart_port port;", "struct timer_list poll;",
    "bool running;", "bool rx;", "bool tx;"]
  abiDefinitions := abi
  registration := ["return lean_register(dev, d, res);"]

end Driver.Linux.Uart
