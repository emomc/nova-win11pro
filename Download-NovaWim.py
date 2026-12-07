import concurrent.futures
import hashlib
import pathlib
import shutil
import subprocess
import sys


URL = "https://github.com/araduti/Nova/releases/download/boot-image/boot.wim"
SOURCES = ("https://gh-proxy.com/" + URL, URL)
LENGTH = 668601391
SHA256 = "029d47831527eacfec6252b89263eb3ee4703dea2b3314079d19cf8fd284e83f"
CHUNK = 8 * 1024 * 1024


def fetch_range(cache, index):
    first = index * CHUNK
    size = min(CHUNK, LENGTH - first)
    piece = cache / f"{index:03d}.part"
    if piece.is_file() and piece.stat().st_size == size:
        return piece

    pending = piece.with_suffix(".download")
    last = first + size - 1
    command = [
        "curl.exe", "--fail", "--silent", "--show-error", "--location",
        "--connect-timeout", "15", "--max-time", "160", "--retry", "1",
        "--range", f"{first}-{last}", "--max-filesize", str(size),
        "--output", str(pending), "--write-out", "%{http_code} %header{content-range}",
    ]
    expected = f"206 bytes {first}-{last}/{LENGTH}"
    for source in SOURCES:
        result = subprocess.run(command + [source], capture_output=True, text=True)
        if not result.returncode and result.stdout.strip() == expected and pending.stat().st_size == size:
            pending.replace(piece)
            return piece
    raise RuntimeError(f"Range {index} failed (curl {result.returncode}, HTTP {result.stdout}).")


def download(output):
    if output.exists():
        raise FileExistsError(output)
    cache = output.parent / "Wim-Download"
    cache.mkdir(exist_ok=True)
    count = (LENGTH + CHUNK - 1) // CHUNK
    parts = {}
    for attempt in range(3):
        failures = []
        with concurrent.futures.ThreadPoolExecutor(max_workers=10) as workers:
            tasks = {workers.submit(fetch_range, cache, index): index for index in range(count) if index not in parts}
            for task in concurrent.futures.as_completed(tasks):
                index = tasks[task]
                try:
                    parts[index] = task.result()
                except RuntimeError as error:
                    failures.append(str(error))
                if len(parts) % 5 == 0 or len(parts) == count:
                    print(f"Nova boot image: {len(parts)}/{count} ranges downloaded.", flush=True)
        if not failures:
            break
        print(f"Attempt {attempt + 1}: {len(failures)} incomplete ranges.", flush=True)
    if len(parts) != count:
        raise RuntimeError(f"Nova boot image is incomplete after retries. {failures[0]}")

    combined = cache / "boot.wim.pending"
    with combined.open("wb") as image:
        for index in range(count):
            with parts[index].open("rb") as part:
                shutil.copyfileobj(part, image)
    with combined.open("rb") as image:
        digest = hashlib.file_digest(image, "sha256").hexdigest()
    if combined.stat().st_size != LENGTH or digest != SHA256:
        raise RuntimeError("Nova's published WIM SHA-256 did not match.")
    combined.replace(output)


if __name__ == "__main__":
    download(pathlib.Path(sys.argv[1]).resolve())
