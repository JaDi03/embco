// SPDX-License-Identifier: MIT
pragma solidity 0.8.37;

/// @notice The part of a shop contract this registry reads: who the shop's agent is.
interface IShopAgent {
    function agent() external view returns (address);
}

/// @title JournalAnchor
/// @notice Public record of each shop's journal on Arc. The agent writes the Merkle root
///         (RFC 9162 tree hash) of the whole journal and how many entries it covers. Anyone can
///         then recompute the root from a copy of the journal and compare: a changed, removed or
///         reordered entry gives a different root. Anchors are only added, never changed.
///         Each agent's anchors form one chain: every anchor after the first covers more entries
///         than the agent's last, at most MAX_GROWTH more, and carries an RFC 9162 consistency
///         proof that its journal starts with the one anchored before, so within a chain the
///         journal can only grow and its past cannot be rewritten. When the owner names a new
///         agent, its first anchor starts a new chain, and anchoredBy shows where it starts.
///         Only the agent the shop contract names can anchor for that shop. A contract that
///         names another agent only writes under its own address, never under a real shop's.
contract JournalAnchor {
    /// @notice The most entries one anchor can add over the previous one.
    uint64 public constant MAX_GROWTH = 10_000;

    struct Anchor {
        bytes32 root;
        uint64 size;
        uint64 anchoredAt;
    }

    mapping(address shop => Anchor[] anchors) private _anchors;

    /// @notice The agent that wrote each anchor of a shop.
    mapping(address shop => mapping(uint256 index => address agent)) public anchoredBy;

    event Anchored(address indexed shop, uint256 indexed index, bytes32 root, uint64 size, address agent);

    error NotShopAgent(address shop, address caller);
    error SizeMustGrow(uint64 last, uint64 size);
    error GrowthTooLarge(uint64 last, uint64 size);
    error NotConsistent();

    /// @param consistency The RFC 9162 consistency proof from the last anchored size to `size`;
    ///        empty when the anchor starts a chain.
    function anchor(address shop, bytes32 root, uint64 size, bytes32[] calldata consistency) external {
        if (IShopAgent(shop).agent() != msg.sender) revert NotShopAgent(shop, msg.sender);
        Anchor[] storage list = _anchors[shop];
        uint256 index = list.length;
        if (index != 0 && anchoredBy[shop][index - 1] == msg.sender) {
            Anchor storage prev = list[index - 1];
            uint64 last = prev.size;
            if (size <= last) revert SizeMustGrow(last, size);
            if (size - last > MAX_GROWTH) revert GrowthTooLarge(last, size);
            if (!_consistent(last, size, prev.root, root, consistency)) revert NotConsistent();
        } else {
            if (size == 0) revert SizeMustGrow(0, size);
            if (size > MAX_GROWTH) revert GrowthTooLarge(0, size);
        }
        list.push(Anchor(root, size, uint64(block.timestamp)));
        anchoredBy[shop][index] = msg.sender;
        emit Anchored(shop, index, root, size, msg.sender);
    }

    /// @dev RFC 9162 section 2.1.4.2: the tree of `n` leaves with `newRoot` starts with the tree of
    ///      `m` leaves with `oldRoot`, where 0 < m < n.
    function _consistent(uint256 m, uint256 n, bytes32 oldRoot, bytes32 newRoot, bytes32[] calldata path)
        private
        pure
        returns (bool)
    {
        if (path.length == 0) return false;
        uint256 i = 0;
        bytes32 start;
        if (m & (m - 1) == 0) {
            start = oldRoot;
        } else {
            start = path[0];
            i = 1;
        }
        uint256 fn = m - 1;
        uint256 sn = n - 1;
        while (fn & 1 == 1) {
            fn >>= 1;
            sn >>= 1;
        }
        bytes32 fr = start;
        bytes32 sr = start;
        for (; i < path.length; i++) {
            if (sn == 0) return false;
            bytes32 c = path[i];
            if (fn & 1 == 1 || fn == sn) {
                fr = _node(c, fr);
                sr = _node(c, sr);
                while (fn != 0 && fn & 1 == 0) {
                    fn >>= 1;
                    sn >>= 1;
                }
            } else {
                sr = _node(sr, c);
            }
            fn >>= 1;
            sn >>= 1;
        }
        return fr == oldRoot && sr == newRoot && sn == 0;
    }

    function _node(bytes32 left, bytes32 right) private pure returns (bytes32) {
        return sha256(abi.encodePacked(bytes1(0x01), left, right));
    }

    function count(address shop) external view returns (uint256) {
        return _anchors[shop].length;
    }

    function anchorAt(address shop, uint256 index) external view returns (Anchor memory) {
        return _anchors[shop][index];
    }

    /// @notice The newest anchor, or an empty one (size 0) when the shop has none yet.
    function latest(address shop) external view returns (Anchor memory) {
        Anchor[] storage list = _anchors[shop];
        if (list.length == 0) return Anchor(bytes32(0), 0, 0);
        return list[list.length - 1];
    }
}
