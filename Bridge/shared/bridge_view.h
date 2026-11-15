// The Bridge's window (bridge_view.mm), for the plug-ins' C++ side.
#ifndef SF_BRIDGE_VIEW_H
#define SF_BRIDGE_VIEW_H

#ifdef __cplusplus
extern "C" {
#endif

/// A new window's content (an NSView, retained); give it to `sf_bridge_view_release` when done.
void *sf_bridge_view_create(void);
/// Puts it in the host's NSView.
void sf_bridge_view_attach(void *view, void *parent);
void sf_bridge_view_release(void *view);
int sf_bridge_view_width(void);
int sf_bridge_view_height(void);
/// The Audio Unit's view factory class (only in the Audio Unit).
const char *sf_bridge_view_factory_name(void);

#ifdef __cplusplus
}
#endif

#endif
