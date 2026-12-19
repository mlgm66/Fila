import Darwin

public enum DirectoryEntryMetadata {
    public static func count(at descriptor: Int32, named name: String) -> UInt32? {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS)
        attributes.dirattr = UInt32(ATTR_DIR_ENTRYCOUNT)
        let headerSize = MemoryLayout<UInt32>.size
        let countOffset = headerSize + MemoryLayout<attribute_set_t>.size
        return withUnsafeTemporaryAllocation(byteCount: countOffset + headerSize, alignment: headerSize) { buffer in
            guard let base = buffer.baseAddress,
                  getattrlistat(descriptor, name, &attributes, base, buffer.count, UInt(FSOPT_NOFOLLOW)) == 0,
                  base.load(as: UInt32.self) == buffer.count
            else { return nil }
            let returned = base.load(fromByteOffset: headerSize, as: attribute_set_t.self)
            guard returned.dirattr & UInt32(ATTR_DIR_ENTRYCOUNT) != 0 else { return nil }
            return base.load(fromByteOffset: countOffset, as: UInt32.self)
        }
    }
}
