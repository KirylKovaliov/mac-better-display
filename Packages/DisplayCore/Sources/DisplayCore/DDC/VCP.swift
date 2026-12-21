/// VCP feature codes (docs/reference/ddc.md, «Коды VCP»). Values are read from the
/// monitor, never assumed from a table.
public enum VCPCode: UInt8, Sendable {
    case brightness = 0x10
    case contrast = 0x12
    /// MCCS audio volume on the LG panels (0x62 on our models — confirm on the spike).
    case volume = 0x62
    case mute = 0x8D
    case inputSelect = 0x60
    case power = 0xD6
    /// LG vendor-specific input switch (phase 9).
    case lgInputSwitch = 0xF4
}
