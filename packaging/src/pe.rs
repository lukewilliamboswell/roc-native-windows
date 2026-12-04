//! Read the execution marker without depending on Windows APIs on the packaging machine.

use object::ReadRef;
use object::pe::{
    IMAGE_DIRECTORY_ENTRY_RESOURCE, IMAGE_NT_OPTIONAL_HDR32_MAGIC, IMAGE_NT_OPTIONAL_HDR64_MAGIC,
    ImageDosHeader, ImageNtHeaders32, ImageNtHeaders64, RT_RCDATA,
};
use object::read::pe::{ImageNtHeaders, ResourceDirectory, optional_header_magic};
use object::read::{ReadCache, ReadCacheOps};
use std::fmt::Display;
use std::io::{self, Read, Seek, SeekFrom};

// Keep this identifier in sync with CLI staging and host startup.
const EXECUTION_MARKER: u16 = 504;

pub(super) fn has_non_shipping_marker(image: impl Read + Seek) -> io::Result<bool> {
    // `ReadCache` reads only the ranges the parser asks for and rejects any
    // range past the end of the file before allocating it.
    let cache = ReadCache::new(Stream {
        inner: image,
        error: None,
    });
    let found = find_marker(&cache);
    match cache.into_inner().error {
        Some(error) => Err(error),
        None => found,
    }
}

fn find_marker<'data>(data: impl ReadRef<'data>) -> io::Result<bool> {
    if !data.read_bytes_at(0, 2).is_ok_and(|magic| magic == b"MZ") {
        return Ok(false);
    }
    let offset = ImageDosHeader::parse(data)
        .map_err(malformed)?
        .nt_headers_offset()
        .into();
    match optional_header_magic(data).map_err(malformed)? {
        IMAGE_NT_OPTIONAL_HDR32_MAGIC => find_in::<ImageNtHeaders32, _>(data, offset),
        IMAGE_NT_OPTIONAL_HDR64_MAGIC => find_in::<ImageNtHeaders64, _>(data, offset),
        _ => Err(malformed("invalid optional header magic")),
    }
}

fn find_in<'data, Pe: ImageNtHeaders, R: ReadRef<'data>>(
    data: R,
    mut offset: u64,
) -> io::Result<bool> {
    let (headers, directories) = Pe::parse(data, &mut offset).map_err(malformed)?;
    // Like the Windows loader, a zero RVA means the image has no resources.
    let Some(directory) = directories.get(IMAGE_DIRECTORY_ENTRY_RESOURCE) else {
        return Ok(false);
    };
    let sections = headers.sections(data, offset).map_err(malformed)?;
    let (start, size) = directory.file_range(&sections).map_err(malformed)?;
    let bytes = data
        .read_bytes_at(start.into(), size.into())
        .map_err(|()| malformed("resource directory extends past the file"))?;
    let resources = ResourceDirectory::new(bytes);
    let root = resources.root().map_err(malformed)?;
    let Some(rcdata) = root
        .entries
        .iter()
        .find(|entry| entry.name_or_id().id() == Some(RT_RCDATA))
    else {
        return Ok(false);
    };
    let Some(names) = rcdata.data(resources).map_err(malformed)?.table() else {
        return Err(malformed("RT_RCDATA is not a directory"));
    };
    // A present marker ID is never accepted in a shipping archive,
    // regardless of the marker payload or language.
    Ok(names
        .entries
        .iter()
        .any(|entry| entry.name_or_id().id() == Some(EXECUTION_MARKER)))
}

fn malformed(detail: impl Display) -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidData,
        format!("invalid executable resource directory: {detail}"),
    )
}

/// Keeps the first I/O error so it is not reported as a malformed executable.
struct Stream<T> {
    inner: T,
    error: Option<io::Error>,
}

impl<T> Stream<T> {
    fn keep<V>(&mut self, result: io::Result<V>) -> Result<V, ()> {
        result.map_err(|error| {
            self.error.get_or_insert(error);
        })
    }
}

impl<T: Read + Seek> ReadCacheOps for Stream<T> {
    fn len(&mut self) -> Result<u64, ()> {
        let result = self.inner.seek(SeekFrom::End(0));
        self.keep(result)
    }

    fn seek(&mut self, pos: u64) -> Result<u64, ()> {
        let result = self.inner.seek(SeekFrom::Start(pos));
        self.keep(result)
    }

    fn read(&mut self, buf: &mut [u8]) -> Result<usize, ()> {
        let result = self.inner.read(buf);
        self.keep(result)
    }

    fn read_exact(&mut self, buf: &mut [u8]) -> Result<(), ()> {
        let result = self.inner.read_exact(buf);
        self.keep(result)
    }
}

#[cfg(test)]
mod tests;
