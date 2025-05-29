//
// virtio device definitions.
// for both the mmio interface, and virtio descriptors.
// only tested with qemu.
//
// the virtio spec:
// https://docs.oasis-open.org/virtio/virtio/v1.1/virtio-v1.1.pdf
//

// virtio mmio control registers, mapped starting at 0x10001000.
// from qemu virtio_mmio.h
pub const VIRTIO_MMIO_MAGIC_VALUE = 0x000; // 0x74726976
pub const VIRTIO_MMIO_VERSION = 0x004; // version; should be 2
pub const VIRTIO_MMIO_DEVICE_ID = 0x008; // device type; 1 is net, 2 is disk
pub const VIRTIO_MMIO_VENDOR_ID = 0x00c; // 0x554d4551
pub const VIRTIO_MMIO_DEVICE_FEATURES = 0x010;
pub const VIRTIO_MMIO_DRIVER_FEATURES = 0x020;
pub const VIRTIO_MMIO_QUEUE_SEL = 0x030; // select queue, write-only
pub const VIRTIO_MMIO_QUEUE_NUM_MAX = 0x034; // max size of current queue, read-only
pub const VIRTIO_MMIO_QUEUE_NUM = 0x038; // size of current queue, write-only
pub const VIRTIO_MMIO_QUEUE_READY = 0x044; // ready bit
pub const VIRTIO_MMIO_QUEUE_NOTIFY = 0x050; // write-only
pub const VIRTIO_MMIO_INTERRUPT_STATUS = 0x060; // read-only
pub const VIRTIO_MMIO_INTERRUPT_ACK = 0x064; // write-only
pub const VIRTIO_MMIO_STATUS = 0x070; // read/write
pub const VIRTIO_MMIO_QUEUE_DESC_LOW = 0x080; // physical address for descriptor table, write-only
pub const VIRTIO_MMIO_QUEUE_DESC_HIGH = 0x084;
pub const VIRTIO_MMIO_DRIVER_DESC_LOW = 0x090; // physical address for available ring, write-only
pub const VIRTIO_MMIO_DRIVER_DESC_HIGH = 0x094;
pub const VIRTIO_MMIO_DEVICE_DESC_LOW = 0x0a0; // physical address for used ring, write-only
pub const VIRTIO_MMIO_DEVICE_DESC_HIGH = 0x0a4;

// status register bits, from qemu virtio_config.h
pub const VIRTIO_CONFIG_S_ACKNOWLEDGE = 1;
pub const VIRTIO_CONFIG_S_DRIVER = 2;
pub const VIRTIO_CONFIG_S_DRIVER_OK = 4;
pub const VIRTIO_CONFIG_S_FEATURES_OK = 8;

// device feature bits
pub const VIRTIO_BLK_F_RO = 5; // Disk is read-only
pub const VIRTIO_BLK_F_SCSI = 7; // Supports scsi command passthru
pub const VIRTIO_BLK_F_CONFIG_WCE = 11; // Writeback mode available in config
pub const VIRTIO_BLK_F_MQ = 12; // support more than one vq
pub const VIRTIO_F_ANY_LAYOUT = 27;
pub const VIRTIO_RING_F_INDIRECT_DESC = 28;
pub const VIRTIO_RING_F_EVENT_IDX = 29;

// this many virtio descriptors.
// must be a power of two.
pub const NUM = 8;

// a single descriptor, from the spec.
pub const virtq_desc = extern struct {
    addr: u64,
    len: u32,
    flags: u16,
    next: u16,
};

pub const VRING_DESC_F_NEXT = 1; // chained with another descriptor
pub const VRING_DESC_F_WRITE = 2; // device writes (vs read)

// the (entire) avail ring, from the spec.
pub const virtq_avail = extern struct {
    flags: u16, // always zero
    idx: u16, // driver will write ring[idx] next
    ring: [NUM]u16, // descriptor numbers of chain heads
    unused: u16,
};

// one entry in the "used" ring, with which the
// device tells the driver about completed requests.
pub const virtq_used_elem = extern struct {
    id: u32, // index of start of completed descriptor chain
    len: u32,
};

pub const virtq_used = extern struct {
    flags: u16, // always zero
    idx: u16, // device increments when it adds a ring[] entry
    ring: [NUM]virtq_used_elem,
};

// these are specific to virtio block devices, e.g. disks,
// described in Section 5.2 of the spec.
pub const VIRTIO_BLK_T_IN = 0; // read the disk
pub const VIRTIO_BLK_T_OUT = 1; // write the disk

// the format of the first descriptor in a disk request.
// to be followed by two more descriptors containing
// the block, and a one-byte status.
pub const virtio_blk_req = extern struct {
    type: u32, // VIRTIO_BLK_T_IN or ..._OUT
    reserved: u32,
    sector: u64,
};
