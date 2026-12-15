import Std

/-! Callback coverage for the pinned USB inventory. An operation can use a
native hook without making that hook programmable. New slots must be assigned
explicitly. tests/usb-authoring.py checks this list against the header index. -/
namespace Driver.Usb.Catalog.Slots

private def members (owner : String) (fields : List String) : List String :=
  fields.map (owner ++ "." ++ ·)

def typeCProviders : List String :=
  members "tcpc_dev" ["init", "get_vbus", "get_current_limit", "get_cc", "is_vbus_vsafe0v",
    "cable_comm_capable", "attempt_vconn_swap_discovery", "set_cc", "apply_rc", "set_polarity",
    "set_orientation", "set_vconn", "set_vbus", "set_current_limit", "set_pd_rx", "set_roles",
    "start_toggling", "try_role", "set_bist_data", "enable_frs", "enable_auto_vbus_discharge",
    "set_auto_vbus_discharge_threshold", "pd_transmit", "frs_sourcing_vbus",
    "set_partner_usb_comm_capable", "check_contaminant"] ++
  members "tcpci_data" ["init", "set_vconn", "start_drp_toggling", "set_vbus",
    "frs_sourcing_vbus", "set_partner_usb_comm_capable", "check_contaminant",
    "attempt_vconn_swap_discovery"] ++
  members "typec_altmode_driver" ["probe", "remove"] ++
  members "typec_altmode_ops" ["enter", "exit", "attention", "vdm", "notify", "activate"] ++
  members "typec_cable_ops" ["enter", "exit", "vdm"] ++
  members "typec_connector" ["attach", "deattach"] ++
  members "typec_mux_desc" ["set"] ++
  members "typec_operations" ["try_role", "vconn_set", "pd_set", "default_usb_mode_set",
    "enter_usb_mode", "dr_set", "pr_set", "port_type_set", "pd_get"] ++
  members "typec_partner_desc" ["attach", "deattach"] ++
  members "typec_retimer_desc" ["set"] ++
  members "typec_switch_desc" ["set"] ++
  members "ucsi_operations" ["read_version", "read_cci", "poll_cci", "read_message_in",
    "sync_control", "async_control", "update_altmodes", "update_connector", "connector_status",
    "add_partner_altmodes", "remove_partner_altmodes"] ++
  members "usb_role_switch_desc" ["set", "get"]

def gadgetProviders : List String :=
  members "g_audio" ["notify"] ++
  members "gether" ["wrap", "unwrap", "open", "close"] ++
  members "gserial" ["connect", "disconnect", "send_break"] ++
  members "usb_composite_driver" ["bind", "unbind", "disconnect", "suspend", "resume"] ++
  members "usb_configuration" ["unbind", "setup"] ++
  members "usb_ep_ops" ["enable", "disable", "dispose", "alloc_request", "free_request", "queue",
    "dequeue", "set_halt", "set_wedge", "fifo_status", "fifo_flush"] ++
  members "usb_function" ["bind", "unbind", "free_func", "set_alt", "get_alt", "disable",
    "setup", "req_match", "suspend", "resume", "get_status", "func_suspend"] ++
  members "usb_function_driver" ["alloc_inst", "alloc_func"] ++
  members "usb_function_instance" ["set_inst_name", "free_func_inst"] ++
  members "usb_gadget_driver" ["bind", "unbind", "setup", "disconnect", "suspend", "resume",
    "reset"] ++
  members "usb_gadget_ops" ["get_frame", "wakeup", "func_wakeup", "set_remote_wakeup",
    "set_selfpowered", "vbus_draw", "vbus_session", "pullup", "ioctl", "get_config_params",
    "udc_start", "udc_stop", "udc_set_speed", "udc_set_ssp_rate", "udc_async_callbacks",
    "match_ep", "check_config"] ++
  members "usb_request" ["complete"]

def otgPhy : List String :=
  members "otg_fsm_ops" ["chrg_vbus", "drv_vbus", "loc_conn", "loc_sof", "start_pulse",
    "start_adp_prb", "start_adp_sns", "add_timer", "del_timer", "start_host", "start_gadget"] ++
  members "phy_companion" ["set_vbus", "start_srp"] ++
  members "ulpi_driver" ["probe", "remove"] ++
  members "ulpi_ops" ["read", "write"] ++
  members "usb_otg" ["set_host", "set_peripheral", "set_vbus", "start_srp", "start_hnp"] ++
  members "usb_phy" ["init", "shutdown", "set_vbus", "set_power", "set_wakeup", "notify_connect",
    "notify_disconnect", "set_suspend", "charger_detect"] ++
  members "usb_phy_io_ops" ["read", "write"]

def audio : List String :=
  members "snd_soc_usb" ["connection_status_cb", "update_offload_route_info"] ++
  members "usb_audio_control" ["set", "get"]

def platform : List String :=
  members "ci_hdrc_platform_data" ["notify_event", "hub_control", "enter_lpm"] ++
  members "ehci_driver_overrides" ["reset", "port_power"] ++
  members "fsl_usb2_platform_data" ["init", "exit"] ++
  members "isp116x_platform_data" ["delay"] ++
  members "musb_hdrc_platform_data" ["set_vbus"] ++
  members "mv_usb_addon_irq" ["poll"] ++
  members "mv_usb_platform_data" ["phy_init", "phy_deinit", "set_vbus"] ++
  members "ohci_driver_overrides" ["reset"] ++
  members "ohci_hcd" ["start_hnp"] ++
  members "omap_musb_board_data" ["set_phy_power", "clear_irq", "set_mode", "reset"] ++
  members "omap_usb_config" ["usb0_init", "usb1_init", "usb2_init", "ocpi_enable", "lb_reset",
    "transceiver_power"] ++
  members "pxaohci_platform_data" ["init", "exit"] ++
  members "r8a66597_platdata" ["port_power"] ++
  members "renesas_usbhs_platform_callback" ["hardware_init", "hardware_exit", "power_ctrl",
    "phy_reset", "get_id", "get_vbus", "set_vbus", "notifier"] ++
  members "s3c2410_hcd_info" ["power_control", "enable_oc", "report_oc"] ++
  members "sl811_platform_data" ["port_power", "reset"] ++
  members "twl4030_usb_data" ["phy_init", "phy_exit", "phy_power", "phy_set_clock", "phy_suspend"] ++
  members "usb_ehci_pdata" ["power_on", "power_off", "power_suspend", "pre_setup"] ++
  members "usb_ohci_pdata" ["power_on", "power_off", "power_suspend"] ++
  members "ux500_musb_board_data" ["dma_filter"] ++
  members "xhci_driver_overrides" ["reset", "start", "add_endpoint", "drop_endpoint",
    "check_bandwidth", "reset_bandwidth", "update_hub_device", "hub_control"] ++
  members "xhci_plat_priv" ["plat_start", "init_quirk", "suspend_quirk", "resume_quirk",
    "post_resume_quirk"]

def monitor : List String :=
  members "usb_mon_operations" ["urb_submit", "urb_submit_error", "urb_complete"]

def serialStream : List String :=
  members "usb_serial_driver" ["open", "close", "write", "write_room", "chars_in_buffer",
    "throttle", "unthrottle", "read_bulk_callback", "write_bulk_callback",
    "prepare_write_buffer"]

def serialCustom : List String :=
  members "usb_serial_driver" ["attach", "calc_num_ports", "disconnect", "release", "port_probe",
    "port_remove", "suspend", "resume", "reset_resume", "ioctl", "get_serial", "set_serial",
    "break_ctl", "tiocmget", "tiocmset", "tiocmiwait", "get_icount", "set_termios",
    "init_termios", "wait_until_sent", "tx_empty", "dtr_rts", "carrier_raised",
    "read_int_callback", "write_int_callback"]

def ecmBinding : List String :=
  members "driver_info" ["bind", "unbind", "status", "set_rx_mode", "manage_power"]

def networkCustom : List String :=
  members "driver_info" ["reset", "stop", "check_connect", "link_reset", "recover", "early_init",
    "indication"] ++
  members "usbatm_driver" ["bind", "heavy_init", "unbind", "atm_start", "atm_stop"]

def storageCustom : List String :=
  members "us_data" ["transport", "transport_reset", "proto_handler", "extra_destructor",
    "suspend_resume_hook"] ++
  members "us_unusual_dev" ["initFunction"]

def usbip : List String :=
  members "usbip_device.eh_ops" ["shutdown", "reset", "unusable"]

def hid : List String :=
  members "hid_device" ["ff_init", "hiddev_connect", "hiddev_disconnect", "hiddev_hid_event",
    "hiddev_report_event"] ++
  members "hid_driver" ["match", "probe", "remove", "raw_event", "event", "report",
    "report_fixup", "input_mapping", "input_mapped", "input_configured", "feature_mapping",
    "suspend", "resume", "reset_resume", "on_hid_hw_open", "on_hid_hw_close"] ++
  members "hid_ll_driver" ["start", "stop", "open", "close", "power", "parse", "request",
    "wait", "raw_request", "output_report", "idle", "may_wakeup"]

end Driver.Usb.Catalog.Slots
