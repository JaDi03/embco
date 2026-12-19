// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice RFC 9162 tree hashes for tests: the root of a journal and the consistency proof between
///         two of its sizes, built the way agent/memory/merkle.py builds them.
library MerkleTree {
    /// @dev Leaf hash of entry `i` of a test journal.
    function leaf(uint256 i) internal pure returns (bytes32) {
        return sha256(abi.encodePacked(bytes1(0x00), bytes32(i)));
    }

    function leaves(uint256 n) internal pure returns (bytes32[] memory out) {
        out = new bytes32[](n);
        for (uint256 i = 0; i < n; i++) {
            out[i] = leaf(i);
        }
    }

    function node(bytes32 left, bytes32 right) internal pure returns (bytes32) {
        return sha256(abi.encodePacked(bytes1(0x01), left, right));
    }

    /// @dev MTH of hashes[from:to].
    function root(bytes32[] memory hashes, uint256 from, uint256 to) internal pure returns (bytes32) {
        uint256 n = to - from;
        if (n == 1) return hashes[from];
        uint256 split = _split(n);
        return node(root(hashes, from, from + split), root(hashes, from + split, to));
    }

    function root(bytes32[] memory hashes) internal pure returns (bytes32) {
        return root(hashes, 0, hashes.length);
    }

    /// @dev PATH(m, D[n]) of RFC 9162 section 2.1.3.1: the inclusion proof of leaf `m`.
    function inclusion(bytes32[] memory hashes, uint256 m) internal pure returns (bytes32[] memory) {
        bytes32[] memory buf = new bytes32[](64);
        uint256 len = _path(hashes, 0, hashes.length, m, buf, 0);
        bytes32[] memory out = new bytes32[](len);
        for (uint256 i = 0; i < len; i++) {
            out[i] = buf[i];
        }
        return out;
    }

    function _path(bytes32[] memory h, uint256 from, uint256 to, uint256 m, bytes32[] memory buf, uint256 len)
        private
        pure
        returns (uint256)
    {
        uint256 n = to - from;
        if (n == 1) return len;
        uint256 split = _split(n);
        if (m < split) {
            len = _path(h, from, from + split, m, buf, len);
            buf[len] = root(h, from + split, to);
        } else {
            len = _path(h, from + split, to, m - split, buf, len);
            buf[len] = root(h, from, from + split);
        }
        return len + 1;
    }

    /// @dev PROOF(m, D[n]) of RFC 9162 section 2.1.4.1.
    function consistency(bytes32[] memory hashes, uint256 m) internal pure returns (bytes32[] memory) {
        bytes32[] memory buf = new bytes32[](64);
        uint256 len = _subproof(hashes, 0, hashes.length, m, true, buf, 0);
        bytes32[] memory out = new bytes32[](len);
        for (uint256 i = 0; i < len; i++) {
            out[i] = buf[i];
        }
        return out;
    }

    function _subproof(
        bytes32[] memory h,
        uint256 from,
        uint256 to,
        uint256 m,
        bool whole,
        bytes32[] memory buf,
        uint256 len
    ) private pure returns (uint256) {
        uint256 n = to - from;
        if (m == n) {
            if (whole) return len;
            buf[len] = root(h, from, to);
            return len + 1;
        }
        uint256 split = _split(n);
        if (m <= split) {
            len = _subproof(h, from, from + split, m, whole, buf, len);
            buf[len] = root(h, from + split, to);
        } else {
            len = _subproof(h, from + split, to, m - split, false, buf, len);
            buf[len] = root(h, from, from + split);
        }
        return len + 1;
    }

    /// @dev The largest power of two below n (n > 1).
    function _split(uint256 n) private pure returns (uint256 k) {
        k = 1;
        while (k << 1 < n) {
            k <<= 1;
        }
    }
}
