//! Graphics trouble the verify loops make happen, as a healthy Mac gives none to test with.

/// Names a file with one word a line for the trouble to meet next: `missed` is a window with no
/// frame ready, `error` a mistake the GPU refuses, and `lost` the GPU going away. Each line is
/// taken off as it's met.
const FAULTS_ENV: &str = "LIVEPRESENTER_GPU_FAULTS";

/// Whether `fault` is the next to meet, taking it off the file.
pub(super) fn meets(fault: &str) -> bool {
    let Some(file) = std::env::var_os(FAULTS_ENV) else {
        return false;
    };
    let lines = std::fs::read_to_string(&file).unwrap_or_default();
    lines
        .strip_prefix(fault)
        .and_then(|rest| rest.strip_prefix('\n'))
        .is_some_and(|rest| std::fs::write(file, rest).is_ok())
}

/// Makes the GPU refuse a buffer, or go away, when that is the next fault to meet.
pub(super) fn cause(device: &wgpu::Device) {
    if meets("error") {
        let _refused = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("a loop's mistake"),
            size: 4,
            usage: wgpu::BufferUsages::MAP_READ | wgpu::BufferUsages::MAP_WRITE,
            mapped_at_creation: false,
        });
    }
    if meets("lost") {
        device.destroy();
        let _ = device.poll(wgpu::PollType::wait_indefinitely());
    }
}
