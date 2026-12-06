// SPDX-License-Identifier: GPL-2.0
#include <linux/fs.h>
#include <linux/init.h>
#include <linux/kernel.h>
#include <linux/proc_fs.h>
#include <linux/seq_file.h>
#include <linux/string.h>

/*
 * Bootloader state is normally exposed through /proc/cmdline.  Report the
 * locked/verified state expected by Play Integrity and key attestation, while
 * dropping any value supplied by the real bootloader so userspace cannot see
 * a conflicting token later in the buffer.
 */
static const char * const cmdline_spoof_keys[] = {
	"androidboot.verifiedbootstate=",
	"androidboot.flash.locked=",
	"androidboot.vbmeta.device_state=",
	"androidboot.veritymode=",
};

static bool cmdline_param_is_spoofed(const char *param, size_t len)
{
	size_t i;

	for (i = 0; i < ARRAY_SIZE(cmdline_spoof_keys); i++) {
		size_t key_len = strlen(cmdline_spoof_keys[i]);

		if (len >= key_len &&
		    !strncmp(param, cmdline_spoof_keys[i], key_len))
			return true;
	}

	return false;
}

static int cmdline_proc_show(struct seq_file *m, void *v)
{
	const char *p = saved_command_line;
	bool first = true;

	while (*p) {
		const char *start;
		size_t len;

		while (*p == ' ' || *p == '\t')
			p++;
		if (!*p)
			break;

		start = p;
		while (*p && *p != ' ' && *p != '\t')
			p++;
		len = p - start;

		if (cmdline_param_is_spoofed(start, len))
			continue;

		if (!first)
			seq_putc(m, ' ');
		seq_write(m, start, len);
		first = false;
	}

	if (!first)
		seq_putc(m, ' ');
	seq_puts(m, "androidboot.verifiedbootstate=green");
	seq_puts(m, " androidboot.flash.locked=1");
	seq_puts(m, " androidboot.vbmeta.device_state=locked");
	seq_puts(m, " androidboot.veritymode=enforcing\n");

	return 0;
}

static int __init proc_cmdline_init(void)
{
	proc_create_single("cmdline", 0, NULL, cmdline_proc_show);
	return 0;
}
fs_initcall(proc_cmdline_init);
