use flate2::{Compression, read::ZlibDecoder, write::ZlibEncoder};
use futures::future::BoxFuture;
use prost::Message;
use std::io::{Read, Write};
use temporalio_common::{
    data_converters::{
        DataConverter, DefaultFailureConverter, PayloadCodec, PayloadConversionError,
        SerializationContextData,
    },
    protos::temporal::api::common::v1::Payload,
};

struct Zlib;

pub fn converter() -> DataConverter {
    DataConverter::new(Default::default(), DefaultFailureConverter::default(), Zlib)
}

type Converted = BoxFuture<'static, Result<Vec<Payload>, PayloadConversionError>>;

fn error(e: impl std::error::Error + Send + Sync + 'static) -> PayloadConversionError {
    PayloadConversionError::EncodingError(Box::new(e))
}

impl PayloadCodec for Zlib {
    fn encode(&self, _: &SerializationContextData, payloads: Vec<Payload>) -> Converted {
        Box::pin(async move {
            payloads
                .into_iter()
                .map(|p| {
                    let mut encoder = ZlibEncoder::new(Vec::new(), Compression::default());
                    encoder.write_all(&p.encode_to_vec()).map_err(error)?;
                    let mut encoded = Payload::default();
                    encoded
                        .metadata
                        .insert("encoding".into(), b"binary/zlib".to_vec());
                    encoded.data = encoder.finish().map_err(error)?;
                    Ok(encoded)
                })
                .collect()
        })
    }

    fn decode(&self, _: &SerializationContextData, payloads: Vec<Payload>) -> Converted {
        Box::pin(async move {
            payloads
                .into_iter()
                .map(|p| {
                    if p.metadata.get("encoding").map(Vec::as_slice) != Some(b"binary/zlib") {
                        return Ok(p);
                    }
                    let mut bytes = Vec::new();
                    ZlibDecoder::new(&p.data[..])
                        .take(16_777_217)
                        .read_to_end(&mut bytes)
                        .map_err(error)?;
                    if bytes.len() > 16_777_216 {
                        return Err(PayloadConversionError::WrongEncoding);
                    }
                    Payload::decode(&bytes[..]).map_err(error)
                })
                .collect()
        })
    }
}
