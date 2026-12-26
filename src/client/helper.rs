use base::message_proto::{Message, VoiceCallRequest, VoiceCallResponse};
use hbb_common::get_time;
use scrap::CodecFormat;
use std::collections::HashMap;

#[derive(Debug, Default)]
pub struct QualityStatus {
    pub speed: Option<String>,
    pub fps: HashMap<usize, i32>,
    pub delay: Option<i32>,
    pub target_bitrate: Option<i32>,
    pub codec_format: Option<CodecFormat>,
    pub chroma: Option<String>,
    pub queue_depth: Option<usize>,
    pub dropped_frames: Option<u64>,
    pub connect_ms: Option<u64>,
    /// JSON, milliseconds of the steps of connecting.
    pub stages: Option<String>,
    pub first_frame_ms: Option<u64>,
    pub decode_ms: Option<f32>,
    pub decode_fps: Option<usize>,
    pub keyframe_requests: Option<u64>,
    pub reconnect_count: Option<usize>,
    pub jitter_ms: Option<u32>,
    pub transport: Option<String>,
    pub quality_mode: Option<String>,
    pub encode_ms: Option<f32>,
    pub server_fps: Option<u32>,
}

#[inline]
pub fn new_voice_call_request(is_connect: bool) -> Message {
    let mut req = VoiceCallRequest::new();
    req.is_connect = is_connect;
    req.req_timestamp = get_time();
    let mut msg = Message::new();
    msg.set_voice_call_request(req);
    msg
}

#[inline]
pub fn new_voice_call_response(request_timestamp: i64, accepted: bool) -> Message {
    let mut resp = VoiceCallResponse::new();
    resp.accepted = accepted;
    resp.req_timestamp = request_timestamp;
    resp.ack_timestamp = get_time();
    let mut msg = Message::new();
    msg.set_voice_call_response(resp);
    msg
}
