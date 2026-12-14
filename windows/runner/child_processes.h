#ifndef RUNNER_CHILD_PROCESSES_H_
#define RUNNER_CHILD_PROCESSES_H_

#include <string>
#include <vector>

// Puts this process in a Windows job that ends every process it starts (xcross
// and the tools xcross runs) when this process ends, however it ends: closing
// the window, a crash or Task Manager. Without it a `devices --watch` outlived
// the window and kept the app's CLI files locked. Call once, before any child
// starts.
void EndChildProcessesWithApp();

// Opens a folder, file or URL with Explorer started outside that job, so the
// window or browser it opens stays open after the app closes. Takes UTF-8.
bool OpenOutsideApp(const std::string& target);

// Starts argv[0] (a full path) with the other arguments outside that job, so
// it keeps running after the app closes (the Studio update installer). Takes
// UTF-8.
bool StartOutsideApp(const std::vector<std::string>& argv);

#endif  // RUNNER_CHILD_PROCESSES_H_
