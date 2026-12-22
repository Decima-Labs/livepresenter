// Loaded into a debug engine by output-close.sh with DYLD_INSERT_LIBRARIES, it presses the close button of the
// window whose title is written to LP_CLOSE_WINDOW, then removes that file. The window can be a hidden one, so the
// loop closes it without putting it on the Mac's screen.
#import <AppKit/AppKit.h>

__attribute__((constructor)) static void watch(void) {
  const char *path = getenv("LP_CLOSE_WINDOW");
  if (!path) return;
  NSString *asked = @(path);
  unsetenv("LP_CLOSE_WINDOW");
  unsetenv("DYLD_INSERT_LIBRARIES");
  static dispatch_source_t timer;
  timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
  dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC, 0);
  dispatch_source_set_event_handler(timer, ^{
    NSString *title = [NSString stringWithContentsOfFile:asked encoding:NSUTF8StringEncoding error:nil];
    if (!title.length) return;
    for (NSWindow *window in NSApp.windows) {
      if (![window.title isEqualToString:title]) continue;
      [NSFileManager.defaultManager removeItemAtPath:asked error:nil];
      [window performClose:nil];
      return;
    }
  });
  dispatch_resume(timer);
}
