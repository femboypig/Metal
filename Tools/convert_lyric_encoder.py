"""Export the original ruBERT-tiny bilingual CLS encoder and test vectors."""
import argparse
import json
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
from transformers import AutoModel, AutoTokenizer

REVISION = "5441c5ea8026d4f6d7505ec004845409f1259fb1"
TOKEN_COUNT = 96
SAMPLES = [
    "Мне одиноко после расставания, я скучаю по тебе.",
    "I'm lonely after the breakup, and I miss you.",
    "I enjoy dancing, sunshine and having fun with my friends.",
    "Мы танцуем с друзьями и радуемся яркому солнцу!",
    "Снег падает на крыши — тихо и медленно. Ёлки в снегу.",
]


class Encoder(torch.nn.Module):
    def __init__(self, model):
        super().__init__()
        self.model = model

    def forward(self, tokens, attention):
        states = self.model.embeddings(input_ids=tokens)
        # BERT's default FP32 minimum becomes -infinity after Core ML's
        # FP16 cast. In the padding mask this can turn zero * -inf into NaN.
        mask = (1.0 - attention[:, None, None, :].to(states.dtype)) * -10_000.0
        encoded = self.model.encoder(states, attention_mask=mask, return_dict=False)
        return encoded[0][:, 0, :]


def main():
    p = argparse.ArgumentParser()
    p.add_argument("snapshot", type=Path)
    p.add_argument("output", type=Path)
    p.add_argument("fixture", type=Path)
    args = p.parse_args()
    torch.set_num_threads(3)
    model, loading = AutoModel.from_pretrained(args.snapshot, local_files_only=True, attn_implementation="eager",
                                             output_loading_info=True)
    if any(name.startswith(("encoder.", "embeddings.")) for name in loading["missing_keys"]):
        raise ValueError(loading)
    encoder = Encoder(model).eval()
    tokenizer = AutoTokenizer.from_pretrained(args.snapshot, local_files_only=True)
    fixtures = []
    with torch.inference_mode():
        for text in SAMPLES:
            item = tokenizer(text, padding="max_length", max_length=TOKEN_COUNT, truncation=True, return_tensors="pt")
            tokens, attention = item["input_ids"].int(), item["attention_mask"].int()
            vector = torch.nn.functional.normalize(model(input_ids=tokens, attention_mask=attention).last_hidden_state[:, 0, :])
            torch.testing.assert_close(torch.nn.functional.normalize(encoder(tokens, attention)), vector,
                                       rtol=1e-5, atol=1e-6)
            fixtures.append(dict(text=text, tokens=tokens.flatten().tolist(),
                mask=attention.flatten().tolist(), vector=vector.flatten().tolist()))
        traced = torch.jit.trace(encoder, (tokens, attention))
    model = ct.convert(traced, inputs=[
        ct.TensorType(name="tokens", shape=(1, TOKEN_COUNT), dtype=np.int32),
        ct.TensorType(name="attention", shape=(1, TOKEN_COUNT), dtype=np.int32)],
        outputs=[ct.TensorType(name="embedding", dtype=np.float32)],
        minimum_deployment_target=ct.target.iOS16, compute_precision=ct.precision.FLOAT16,
        skip_model_load=True)
    model.author = "David Dale (cointegrated), converted for Metal"
    model.license = "MIT"
    model.user_defined_metadata["upstreamRevision"] = REVISION
    model.save(str(args.output))
    args.fixture.write_text(json.dumps(fixtures, ensure_ascii=False, indent=2) + "\n")
    v = np.array([item["vector"] for item in fixtures])
    print(np.round(v @ v.T, 3))


if __name__ == "__main__":
    main()
