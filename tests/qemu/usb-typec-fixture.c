// SPDX-License-Identifier: GPL-2.0-only
#include <linux/device.h>
#include <linux/err.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/slab.h>
#include <linux/usb/gadget.h>
#include <linux/usb/role.h>
#include <linux/usb/typec.h>

#define FIXTURE_NAME "lean-usb-typec"
#define CONTROLLER_NAME "dummy_udc.0"

struct usb_typec_fixture {
	struct typec_capability capability;
	struct typec_port *port;
	struct typec_partner *partner;
	struct usb_role_switch *role_switch;
	struct device *controller;
	struct device *host;
	enum usb_role role;
	struct mutex lock;
};

static int match_gadget(struct device *dev, const void *data)
{
	return dev->bus && !strcmp(dev->bus->name, "gadget");
}

static int fixture_set_vbus(struct usb_typec_fixture *fixture, bool powered)
{
	struct device *gadget_dev;
	int ret = -ENODEV;

	if (!IS_REACHABLE(CONFIG_USB_DUMMY_HCD))
		return ret;

	/* Keep UDC removal out of the lookup and VBUS notification. The gadget
	 * core owns deferred connect/disconnect and drains it on UDC removal.
	 */
	device_lock(fixture->controller);
	gadget_dev = device_find_child(fixture->controller, NULL, match_gadget);
	if (gadget_dev) {
		struct usb_gadget *gadget = dev_to_usb_gadget(gadget_dev);

		usb_udc_vbus_handler(gadget, powered);
		/* Drop the pull-up before starting the other data path. */
		ret = powered ? 0 : usb_gadget_disconnect(gadget);
		put_device(gadget_dev);
	}
	device_unlock(fixture->controller);
	return ret;
}

static int fixture_start_host(struct usb_typec_fixture *fixture)
{
	int ret;

	if (!fixture->host)
		return 0;
	ret = device_attach(fixture->host);
	return ret > 0 ? 0 : ret ?: -ENODEV;
}

static void fixture_stop_host(struct usb_typec_fixture *fixture)
{
	if (fixture->host)
		device_release_driver(fixture->host);
}

static int fixture_set_role(struct usb_role_switch *sw, enum usb_role role)
{
	struct usb_typec_fixture *fixture = usb_role_switch_get_drvdata(sw);
	int ret;

	if (role == USB_ROLE_HOST) {
		ret = fixture_set_vbus(fixture, false);
		if (ret)
			return ret;
		ret = fixture_start_host(fixture);
		if (ret && fixture->role == USB_ROLE_DEVICE)
			fixture_set_vbus(fixture, true);
	} else {
		fixture_stop_host(fixture);
		ret = fixture_set_vbus(fixture, role == USB_ROLE_DEVICE);
		if (ret && role == USB_ROLE_DEVICE && fixture->role == USB_ROLE_HOST)
			fixture_start_host(fixture);
	}

	if (!ret)
		fixture->role = role;
	return ret;
}

static int fixture_set_data_role(struct typec_port *port, enum typec_data_role role)
{
	struct usb_typec_fixture *fixture = typec_get_drvdata(port);
	int ret = -ENOTCONN;

	mutex_lock(&fixture->lock);
	if (fixture->partner) {
		ret = usb_role_switch_set_role(fixture->role_switch,
					       role == TYPEC_HOST ? USB_ROLE_HOST : USB_ROLE_DEVICE);
		if (!ret)
			typec_set_data_role(port, role);
	}
	mutex_unlock(&fixture->lock);
	return ret;
}

static const struct typec_operations fixture_typec_ops = {
	.dr_set = fixture_set_data_role,
};

/* The caller holds fixture->lock throughout the partner transition. */
static int fixture_set_connected(struct usb_typec_fixture *fixture, bool connected)
{
	struct typec_partner_desc desc = {};
	struct typec_partner *partner;
	int ret;

	if (connected == !!fixture->partner)
		return 0;
	if (!connected) {
		ret = usb_role_switch_set_role(fixture->role_switch, USB_ROLE_NONE);
		if (ret && ret != -ENODEV)
			return ret;
		typec_unregister_partner(fixture->partner);
		fixture->partner = NULL;
		return 0;
	}

	partner = typec_register_partner(fixture->port, &desc);
	if (IS_ERR(partner))
		return PTR_ERR(partner);
	ret = usb_role_switch_set_role(fixture->role_switch, USB_ROLE_DEVICE);
	if (ret) {
		typec_unregister_partner(partner);
		return ret;
	}
	fixture->partner = partner;
	typec_set_data_role(fixture->port, TYPEC_DEVICE);
	return 0;
}

static ssize_t connected_show(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct usb_typec_fixture *fixture = dev_get_drvdata(dev);
	bool connected;

	mutex_lock(&fixture->lock);
	connected = fixture->partner != NULL;
	mutex_unlock(&fixture->lock);
	return sysfs_emit(buf, "%d\n", connected);
}

static ssize_t connected_store(struct device *dev, struct device_attribute *attr,
			       const char *buf, size_t count)
{
	struct usb_typec_fixture *fixture = dev_get_drvdata(dev);
	bool connected;
	int ret;

	ret = kstrtobool(buf, &connected);
	if (ret)
		return ret;
	mutex_lock(&fixture->lock);
	ret = fixture_set_connected(fixture, connected);
	mutex_unlock(&fixture->lock);
	return ret ? ret : count;
}
static DEVICE_ATTR_RW(connected);

static ssize_t role_show(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct usb_typec_fixture *fixture = dev_get_drvdata(dev);

	return sysfs_emit(buf, "%s\n", usb_role_string(usb_role_switch_get_role(fixture->role_switch)));
}
static DEVICE_ATTR_RO(role);

static struct attribute *fixture_attrs[] = {
	&dev_attr_connected.attr,
	&dev_attr_role.attr,
	NULL,
};
ATTRIBUTE_GROUPS(fixture);

static void fixture_put_device(void *data)
{
	put_device(data);
}

static struct device *fixture_find_host(void)
{
	struct device_node *node;

	for_each_compatible_node(node, NULL, "lean-demo,versal-dwc3-host") {
		if (of_property_read_bool(node, "lean-demo,role-controlled-host")) {
			struct device *host = bus_find_device_by_of_node(&platform_bus_type, node);

			of_node_put(node);
			return host ?: ERR_PTR(-EPROBE_DEFER);
		}
	}
	return NULL;
}

static int fixture_probe(struct platform_device *pdev)
{
	struct usb_role_switch_desc role_desc = {
		.name = FIXTURE_NAME,
		.set = fixture_set_role,
	};
	struct device *dev = &pdev->dev;
	struct usb_typec_fixture *fixture;
	int ret;

	fixture = devm_kzalloc(dev, sizeof(*fixture), GFP_KERNEL);
	if (!fixture)
		return -ENOMEM;
	ret = devm_mutex_init(dev, &fixture->lock);
	if (ret)
		return ret;
	fixture->controller = bus_find_device_by_name(&platform_bus_type, NULL, CONTROLLER_NAME);
	if (!fixture->controller)
		return -EPROBE_DEFER;
	ret = devm_add_action_or_reset(dev, fixture_put_device, fixture->controller);
	if (ret)
		return ret;
	if (!device_link_add(dev, fixture->controller, DL_FLAG_AUTOREMOVE_CONSUMER))
		return -ENOMEM;
	fixture->host = fixture_find_host();
	if (IS_ERR(fixture->host))
		return PTR_ERR(fixture->host);
	if (fixture->host) {
		ret = devm_add_action_or_reset(dev, fixture_put_device, fixture->host);
		if (ret)
			return ret;
	}

	platform_set_drvdata(pdev, fixture);
	role_desc.driver_data = fixture;
	fixture->role_switch = usb_role_switch_register(dev, &role_desc);
	if (IS_ERR(fixture->role_switch))
		return PTR_ERR(fixture->role_switch);

	fixture->capability = (struct typec_capability) {
		.type = TYPEC_PORT_DRP,
		.data = TYPEC_PORT_DRD,
		.revision = 0x0120,
		.prefer_role = TYPEC_NO_PREFERRED_ROLE,
		.driver_data = fixture,
		.ops = &fixture_typec_ops,
	};
	fixture->port = typec_register_port(dev, &fixture->capability);
	if (IS_ERR(fixture->port)) {
		ret = PTR_ERR(fixture->port);
		goto unregister_switch;
	}

	ret = usb_role_switch_set_role(fixture->role_switch, USB_ROLE_NONE);
	if (!ret)
		return 0;
	if (ret == -ENODEV)
		ret = -EPROBE_DEFER;
	typec_unregister_port(fixture->port);

unregister_switch:
	usb_role_switch_unregister(fixture->role_switch);
	return ret;
}

static void fixture_remove(struct platform_device *pdev)
{
	struct usb_typec_fixture *fixture = platform_get_drvdata(pdev);

	mutex_lock(&fixture->lock);
	fixture_set_connected(fixture, false);
	mutex_unlock(&fixture->lock);
	typec_unregister_port(fixture->port);
	usb_role_switch_unregister(fixture->role_switch);
}

static struct platform_driver fixture_driver = {
	.probe = fixture_probe,
	.remove = fixture_remove,
	.driver = {
		.name = FIXTURE_NAME,
		.dev_groups = fixture_groups,
	},
};

static struct platform_device *fixture_device;

static int __init fixture_init(void)
{
	int ret;

	ret = platform_driver_register(&fixture_driver);
	if (ret)
		return ret;
	fixture_device = platform_device_register_simple(FIXTURE_NAME, PLATFORM_DEVID_NONE,
							 NULL, 0);
	if (IS_ERR(fixture_device)) {
		platform_driver_unregister(&fixture_driver);
		return PTR_ERR(fixture_device);
	}
	return 0;
}
module_init(fixture_init);

static void __exit fixture_exit(void)
{
	platform_device_unregister(fixture_device);
	platform_driver_unregister(&fixture_driver);
}
module_exit(fixture_exit);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Virtual USB Type-C port routing a dummy UDC through the role switch");
