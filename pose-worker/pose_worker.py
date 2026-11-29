"""Local-only BGRA frame pipe -> MediaPipe Pose -> JSON; no camera or files."""
import argparse
import hashlib
import json
import sys


def emit(value):
    sys.stdout.write(json.dumps(value, allow_nan=False, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def read_exact_into(stream, buffer):
    remaining = memoryview(buffer)
    while remaining:
        count = stream.readinto(remaining)
        if not count:
            raise EOFError("incomplete frame")
        remaining = remaining[count:]


def run(model_path, expected_hash, use_gpu):
    import mediapipe as mp
    import numpy as np

    with open(model_path, "rb") as model_file:
        if hashlib.file_digest(model_file, "sha256").hexdigest() != expected_hash:
            raise ValueError("model checksum mismatch")
    options = mp.tasks.vision.PoseLandmarkerOptions(
        base_options=mp.tasks.BaseOptions(
            model_asset_path=model_path,
            delegate=mp.tasks.BaseOptions.Delegate.GPU if use_gpu else mp.tasks.BaseOptions.Delegate.CPU,
        ),
        running_mode=mp.tasks.vision.RunningMode.VIDEO,
        num_poses=2,
        min_pose_detection_confidence=0.5,
        min_pose_presence_confidence=0.5,
        min_tracking_confidence=0.5,
        output_segmentation_masks=False,
    )
    with mp.tasks.vision.PoseLandmarker.create_from_options(options) as detector:
        emit({"ready": True, "version": mp.__version__})
        last_timestamp = -1
        pixels = bytearray()
        rgb = None
        channels = 4 if use_gpu else 3
        image_format = mp.ImageFormat.SRGBA if use_gpu else mp.ImageFormat.SRGB
        while header_line := sys.stdin.buffer.readline():
            header = json.loads(header_line)
            width, height, row_bytes = header["width"], header["height"], header["rowBytes"]
            timestamp = header["timestampMS"]
            if not (0 < width <= 4096 and 0 < height <= 4096 and width * 4 <= row_bytes <= width * 4 + 4096):
                raise ValueError("invalid frame dimensions")
            if timestamp <= last_timestamp:
                raise ValueError("timestamps must increase")
            size = row_bytes * height
            if len(pixels) != size:
                pixels = bytearray(size)
            read_exact_into(sys.stdin.buffer, pixels)
            rows = np.frombuffer(pixels, dtype=np.uint8).reshape(height, row_bytes)
            bgra = rows[:, :width * 4].reshape(height, width, 4)
            if rgb is None or rgb.shape[:2] != (height, width):
                rgb = np.empty((height, width, channels), dtype=np.uint8)
                if use_gpu:
                    rgb[:, :, 3] = 255
            # Copy each channel directly into the packed destination.
            rgb[:, :, 0] = bgra[:, :, 2]
            rgb[:, :, 1] = bgra[:, :, 1]
            rgb[:, :, 2] = bgra[:, :, 0]
            image = mp.Image(image_format=image_format, data=rgb)
            result = detector.detect_for_video(image, timestamp)
            last_timestamp = timestamp
            poses = [[{"x": p.x, "y": p.y,
                       "confidence": min(p.visibility or 0.0, p.presence or 0.0)}
                      for p in pose] for pose in result.pose_landmarks]
            emit({"timestampMS": timestamp, "poses": poses})


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--gpu", action="store_true")
    args = parser.parse_args()
    try:
        run(args.model, args.sha256, args.gpu)
    except (BrokenPipeError, EOFError):
        return
    except Exception as error:
        emit({"error": str(error)})
        raise SystemExit(1)


if __name__ == "__main__":
    main()
