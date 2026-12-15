# USB bulk character-device lifetime

This profile binds one exact USB interface and exposes a blocking character device with one packet per nonempty operation. The model selects a queue depth from one through sixteen across all open files and both transfer directions. The source paths below refer to Linux 7.1.8.

## Binding and open

- Match the device and interface in the static `usb_device_id` table. In probe, recheck the static match and validate the selected bulk IN/OUT pair in the current alternate setting. Set `.no_dynamic_id = 1` for this static-only profile.
- Initialize the binding's `kref`, mutex, wait queue, anchor and interface data before calling `usb_register_dev()`. Use the class name format `<stem>%d`. The 20-byte USB core name buffer leaves 16 bytes for the node stem when the minor has three digits. The generated module requires `CONFIG_USB_DYNAMIC_MINORS=y` at compile time. USB core assigns the minor. A static allocation would require a reserved range.
- Link the initialized binding and its interface into a driver-wide list under a mutex before calling `usb_register_dev()`. The interface starts with minor `-1`. USB core assigns the minor and publishes the file operations and node under the write side of `minor_rwsem`. On registration failure, the minor stays at `-1` and probe unlinks the entry, clears interface data and releases the binding. Finish all fallible setup before registration.
- USB core holds the read side of `minor_rwsem` across the driver's `.open`. Under the list mutex, find an entry whose interface minor equals `iminor(inode)`, take a reference to its binding and store the binding in `file->private_data`. Return `-ENODEV` if the entry is absent. A successful registration is visible to the first open because the entry was already linked. `stream_open()` enables simultaneous unpositioned reads and writes. The file operations use `.owner = THIS_MODULE`.
- Both core registration calls take the write side of `minor_rwsem`. Call them with both driver mutexes unlocked. The list entry borrows the interface through unlink. The syscall borrows the interface and its parent device while checking admission under the binding mutex and through slot return for an admitted transfer. USB core keeps both objects alive through disconnect. `.release` drops the file's reference, and the last reference frees the binding.

Kernel references `drivers/usb/core/{driver,file,message,usb}.c`, `drivers/usb/core/Kconfig`, `include/linux/usb.h`, `Documentation/core-api/kref.rst`, and `fs/{open,read_write,file_table}.c`.

## Submit and retire one URB

1. Bound the transfer length and prepare a fresh URB, an on-stack completion, and a DMA-safe `kmalloc` buffer. For OUT, complete `copy_from_user()` before admission. The slot limit covers admitted operations. Concurrent callers can also hold buffers during preparation or a user copy.
2. Under the binding mutex, return `-ENODEV` for a dead binding and `-EAGAIN` for a full queue. Verify that the exact pair is still present in the current alternate setting and that the pipes resolve to the validated and enabled endpoints. Build the direction-specific URB and reserve a slot under the same mutex. The disconnect wait observes the count with `READ_ONCE()`. Count updates use `WRITE_ONCE()` and returning the last slot wakes the drain wait queue.
3. Anchor the URB, then call `usb_submit_urb(urb, GFP_KERNEL)` without releasing the mutex. Handle submission errors even after the endpoint checks. On failure, unanchor and return the slot. Every successful submission invokes the completion callback exactly once.
4. Release the mutex and wait with `wait_for_completion_interruptible_timeout()`. The callback only calls `complete()`. Always call `usb_kill_urb()` after the wait, including on a positive result, before reading URB results or freeing the transfer buffer, URB, or stack context. USB core unanchors before invoking the callback and decrements the URB use count afterward. The completion wakes the syscall, and `usb_kill_urb()` waits until the callback has returned and the transfer is idle.
5. Evaluate the transfer result and return the slot under the binding mutex. Free the URB before an IN `copy_to_user()`. The file's reference keeps the binding live through the syscall. The packet ABI accepts shorter IN transfers with a nonempty payload and requires the full framed length for OUT. A timeout or signal may race with completion, and an OUT request can have transferred bytes before cancellation. While the binding is live, report a signal after submission as `-EINTR` to prevent automatic replay.

Kernel references `drivers/usb/core/{driver,hcd,message,urb}.c`, `include/linux/{usb,wait}.h`, `kernel/sched/completion.c`, and `Documentation/kernel-hacking/hacking.rst`.

## Disconnect and minor reuse

1. Unlink the binding under the list mutex to stop new opens. Mark the binding dead under its own mutex to stop new submissions. Release both mutexes before `usb_deregister_dev()`. USB core releases the minor under its write lock, then resets `intf->minor` to `-1` after unlocking. Unlinking first keeps `.open` from reading the old interface's minor during that reset or selecting it after reuse.
2. Clear the interface data. Call `usb_kill_anchored_urbs()` and wait for the submitted-operation count to reach zero with both private mutexes unlocked. Anchor cancellation stops callbacks, and the slot drain ensures the syscalls' own `usb_kill_urb()` calls have returned. USB core requires these calls to finish before `disconnect()` returns. User copies occur outside the counted interval. Keep USB device locking, reset and synchronous runtime PM operations out of that interval because USB core can call disconnect with device locks held.
3. Clear the binding's borrowed interface pointer and drop the binding reference. Retained files reject new transport operations with `-ENODEV`. A read that already has its result may finish copying its private buffer after disconnect. A later probe creates its own binding even if it reuses the minor.

The driver sets `.soft_unbind = 1` so its disconnect callback closes admission and cancels transfers on a still-attached device. USB core can disable endpoints and complete URBs before the callback on physical removal. A syscall that observes that result before the binding turns dead can return the USB transport error.

Kernel references `drivers/usb/core/{driver,file,hcd,urb}.c` and `Documentation/driver-api/usb/callbacks.rst`.
