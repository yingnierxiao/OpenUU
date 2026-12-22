use std::net::{IpAddr, Ipv4Addr};

use crate::error::Result;

/// 宿主分配的单个 RFC1918 私网；不根据目标地址自行扩大网段。
#[derive(Clone, Copy)]
pub struct MeshNetwork {
    network: u32,
    mask: u32,
}

impl MeshNetwork {
    pub fn new(network: Ipv4Addr, prefix: u8) -> Result<Self> {
        if !(8..=32).contains(&prefix) {
            return Err(super::invalid("invalid mesh network prefix"));
        }
        let mask = u32::MAX << (32 - prefix);
        let address = u32::from(network);
        let last = Ipv4Addr::from(address | !mask);
        if address & mask != address || !network.is_private() || !last.is_private() {
            return Err(super::invalid(
                "mesh network must be an aligned private IPv4 CIDR",
            ));
        }
        Ok(Self {
            network: address,
            mask,
        })
    }

    pub fn contains(self, address: IpAddr) -> bool {
        match address {
            IpAddr::V4(ip) => u32::from(ip) & self.mask == self.network,
            IpAddr::V6(_) => false,
        }
    }

    #[cfg(test)]
    pub(super) fn loopback() -> Self {
        Self {
            network: u32::from(Ipv4Addr::LOCALHOST),
            mask: u32::MAX,
        }
    }
}
