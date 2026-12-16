"""Minimal ONNX IR v8 writer for a ReLU MLP (no external onnx package).

Opset 17; graph = MatMul + Add (+ Relu) layers with float32 initializers and
a dynamic batch dimension. Verified against torch outputs through the existing
onnxruntime package in train_move_model.py.
"""

from __future__ import annotations

import struct
from pathlib import Path

import numpy as np


def _varint(value: int) -> bytes:
    if value < 0:
        value += 1 << 64
    out = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        out.append(byte | (0x80 if value else 0))
        if not value:
            return bytes(out)


def _field_varint(field: int, value: int) -> bytes:
    return _varint(field << 3 | 0) + _varint(int(value))


def _field_bytes(field: int, payload: bytes) -> bytes:
    return _varint(field << 3 | 2) + _varint(len(payload)) + payload


def _field_string(field: int, value: str) -> bytes:
    return _field_bytes(field, value.encode("utf-8"))


def _field_float_packed(field: int, values: np.ndarray) -> bytes:
    raw = b"".join(struct.pack("<f", float(value)) for value in values.reshape(-1))
    return _field_bytes(field, raw)


def _tensor_proto(name: str, array: np.ndarray, data_type: int = 1) -> bytes:
    array = np.asarray(array)
    out = bytearray()
    for dim in array.shape:
        out += _field_varint(1, int(dim))
    out += _field_varint(2, data_type)
    out += _field_float_packed(4, array.astype(np.float32))
    out += _field_string(8, name)
    return bytes(out)


def _dimension(value: int | None = None, param: str | None = None) -> bytes:
    if param is not None:
        return _field_string(1, param)
    return _field_varint(2, int(value or 0))


def _value_info(name: str, dims: list[int | None], dim_params: list[str | None] | None = None) -> bytes:
    shape = bytearray()
    for index, dim in enumerate(dims):
        param = dim_params[index] if dim_params is not None else None
        shape += _field_bytes(1, _dimension(dim, param))
    tensor_type = _field_varint(1, 1) + _field_bytes(2, bytes(shape))
    type_proto = _field_bytes(1, tensor_type)
    return _field_string(1, name) + _field_bytes(2, type_proto)


def _node(op_type: str, inputs: list[str], outputs: list[str], name: str) -> bytes:
    out = bytearray()
    for item in inputs:
        out += _field_string(1, item)
    for item in outputs:
        out += _field_string(2, item)
    out += _field_string(3, name)
    out += _field_string(4, op_type)
    return bytes(out)


def write_mlp_onnx(
    layers: list[tuple[np.ndarray, np.ndarray]],
    input_dim: int,
    output_dim: int,
    path: Path,
) -> None:
    nodes: list[bytes] = []
    initializers: list[bytes] = []
    current = "features"
    for layer_index, (weight, bias) in enumerate(layers):
        weight = np.asarray(weight, dtype=np.float32)  # [out, in]
        bias = np.asarray(bias, dtype=np.float32)  # [out]
        in_dim = weight.shape[1]
        weight_t = weight.T.copy()  # [in, out] for MatMul
        weight_name = f"W{layer_index}"
        bias_name = f"b{layer_index}"
        matmul_out = f"matmul{layer_index}"
        add_out = f"add{layer_index}"
        initializers.append(_tensor_proto(weight_name, weight_t))
        initializers.append(_tensor_proto(bias_name, bias))
        nodes.append(_node("MatMul", [current, weight_name], [matmul_out], f"matmul_{layer_index}"))
        nodes.append(_node("Add", [matmul_out, bias_name], [add_out], f"add_{layer_index}"))
        current = add_out
        if layer_index < len(layers) - 1:
            relu_out = f"relu{layer_index}"
            nodes.append(_node("Relu", [current], [relu_out], f"relu_{layer_index}"))
            current = relu_out
    # Rename final output to "logits" without an extra op: adjust last node output name.
    nodes[-1] = nodes[-1].replace(
        _field_string(2, current), _field_string(2, "logits")
    )
    graph = bytearray()
    for node in nodes:
        graph += _field_bytes(1, node)
    graph += _field_string(2, "mlp")
    for init in initializers:
        graph += _field_bytes(5, init)
    graph += _field_bytes(11, _value_info("features", [None, input_dim], ["batch", None]))
    graph += _field_bytes(12, _value_info("logits", [None, output_dim], ["batch", None]))
    opset = _field_varint(2, 17)
    model = bytearray()
    model += _field_varint(1, 8)  # ir_version
    model += _field_string(2, "vector-breach-mini-onnx")
    model += _field_bytes(7, bytes(graph))
    model += _field_bytes(8, opset)
    Path(path).write_bytes(bytes(model))
