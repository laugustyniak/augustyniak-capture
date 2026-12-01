#ifndef FLUTTER_MY_APPLICATION_H_
#define FLUTTER_MY_APPLICATION_H_

#include <gtk/gtk.h>

G_DECLARE_FINAL_TYPE(MyApplication,
                     my_application,
                     MY,
                     APPLICATION,
                     GtkApplication)

/**
 * my_application_new:
 *
 * Creates a new Flutter-based application.
 *
 * Returns: a new #MyApplication.
 */
MyApplication* my_application_new();

// Blocks until its stdin closes, then restores the cold-start shortcut. The
// app launches this mode before removing that binding, so a crash releases the
// pipe and cannot strand the shortcut disabled.
int run_legacy_recording_shortcut_watchdog();

#endif  // FLUTTER_MY_APPLICATION_H_
