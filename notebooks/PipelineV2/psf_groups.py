from __future__ import annotations

import numpy as np
from astropy.nddata import Cutout2D
from astropy.table import Table
from photutils.psf import ImagePSF, PSFPhotometry
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import connected_components


def extract_source_geometry(source_table):
    positions = np.column_stack(
        (
            np.asarray(source_table["xcentroid"], dtype=float),
            np.asarray(source_table["ycentroid"], dtype=float),
        )
    )
    pair_distances = np.linalg.norm(
        positions[:, np.newaxis] - positions[np.newaxis, :],
        axis=2,
    )
    return positions, pair_distances


def magnitude_marker_sizes(magnitudes, minimum=8, maximum=128):
    magnitude_range = magnitudes.max() - magnitudes.min()
    if magnitude_range == 0:
        return np.full(len(magnitudes), (minimum + maximum) / 2)
    brightness = (magnitudes.max() - magnitudes) / magnitude_range
    return minimum + (maximum - minimum) * brightness


def classify_sources(positions, pair_distances, image_shape, threshold, border_margin):
    height, width = image_shape
    near_border = (
        (positions[:, 0] < border_margin)
        | (positions[:, 1] < border_margin)
        | (positions[:, 0] > width - border_margin)
        | (positions[:, 1] > height - border_margin)
    )
    close_pairs = pair_distances <= threshold
    np.fill_diagonal(close_pairs, False)
    return near_border, close_pairs.any(axis=1)


def build_source_groups(source_table, positions, pair_distances, threshold):
    close_pairs = pair_distances <= threshold
    np.fill_diagonal(close_pairs, False)
    group_count, group_ids = connected_components(
        csr_matrix(close_pairs),
        directed=False,
    )
    group_sizes = np.bincount(group_ids)
    groups = []

    for component_id in range(group_count):
        member_indices = np.flatnonzero(group_ids == component_id)
        brightest_index = member_indices[
            np.argmax(np.asarray(source_table["flux"][member_indices], dtype=float))
        ]
        group_points = positions[member_indices]
        groups.append(
            {
                "component_id": component_id,
                "group_id": int(source_table["id"][brightest_index]),
                "member_indices": member_indices,
                "members": np.asarray(source_table["id"][member_indices], dtype=int),
                "size": len(member_indices),
                "center": group_points.mean(axis=0),
                "points": group_points,
            }
        )

    groups.sort(key=lambda group: (-group["size"], group["group_id"]))
    return groups, group_ids, group_sizes


def build_group_frames(groups, frame_margin=32, size_quantum=32):
    frames = []
    for group in groups:
        lower = group["points"].min(axis=0)
        upper = group["points"].max(axis=0)
        center = (lower + upper) / 2
        required_size = upper - lower + 2 * frame_margin
        size = np.ceil(required_size / size_quantum).astype(int) * size_quantum
        frames.append(
            {
                "group_id": group["group_id"],
                "origin": center - size / 2,
                "size": size,
                "center": center,
            }
        )
    return frames


def build_voronoi_segments(vor, group_ids, group_sizes):
    center = vor.points.mean(axis=0)
    radius = 4 * np.ptp(vor.points, axis=0).max()
    segments = []

    for ridge_vertices, ridge_points in zip(vor.ridge_vertices, vor.ridge_points):
        left_group = group_ids[ridge_points[0]]
        right_group = group_ids[ridge_points[1]]
        if left_group == right_group and group_sizes[left_group] > 1:
            continue

        merged_boundary = (
            group_sizes[left_group] > 1 or group_sizes[right_group] > 1
        )
        if -1 not in ridge_vertices:
            segment = vor.vertices[ridge_vertices]
        else:
            finite_index = (
                ridge_vertices[0] if ridge_vertices[0] >= 0 else ridge_vertices[1]
            )
            finite_vertex = vor.vertices[finite_index]
            tangent = vor.points[ridge_points[1]] - vor.points[ridge_points[0]]
            direction = np.array([-tangent[1], tangent[0]])
            direction /= np.linalg.norm(direction)
            if np.dot(finite_vertex - center, direction) < 0:
                direction *= -1
            segment = np.asarray([finite_vertex, finite_vertex + radius * direction])

        segments.append((segment, "orange" if merged_boundary else "dimgray"))

    return segments


def prepare_group_cutout(image, group, frames):
    frame = next(frame for frame in frames if frame["group_id"] == group["group_id"])
    cutout = Cutout2D(
        image,
        frame["center"],
        (frame["size"][1], frame["size"][0]),
        mode="partial",
        fill_value=np.nan,
    )
    return cutout, frame


def select_group_sources(source_table, group, cutout):
    stars = [source_table[source_table["id"] == i][0] for i in group["members"]]
    positions = np.asarray(
        [
            cutout.to_cutout_position((star["xcentroid"], star["ycentroid"]))
            for star in stars
        ]
    )
    return stars, positions


def recover_group_psf(
    image,
    source_positions,
    peak_amplitudes,
    psf_size=(63, 63),
    regularization_fraction=1e-3,
):
    sky = np.nanmedian(image)
    frequency_y = np.fft.fftfreq(image.shape[0])[:, np.newaxis]
    frequency_x = np.fft.fftfreq(image.shape[1])[np.newaxis, :]
    source_spectrum = np.zeros(image.shape, dtype=complex)

    for amplitude, (x, y) in zip(peak_amplitudes, source_positions, strict=True):
        source_spectrum += amplitude * np.exp(
            -2j * np.pi * (frequency_x * x + frequency_y * y)
        )

    source_power = np.abs(source_spectrum) ** 2
    regularization = regularization_fraction * np.max(source_power)
    recovered_spectrum = (
        np.fft.fft2(image - sky)
        * np.conj(source_spectrum)
        / (source_power + regularization)
    )
    psf_data = np.fft.fftshift(np.fft.ifft2(recovered_spectrum).real)
    center = np.asarray(psf_data.shape) // 2
    half_y, half_x = np.asarray(psf_size) // 2
    psf_data = psf_data[
        center[0] - half_y : center[0] + half_y + 1,
        center[1] - half_x : center[1] + half_x + 1,
    ]
    psf_data = np.maximum(psf_data - np.nanmedian(psf_data), 0.0)
    psf_data /= np.sum(psf_data)
    return psf_data, sky


def fit_group_psf(image, sky, positions, stars, psf_data, error=None):
    init_params = Table(
        {
            "x_init": positions[:, 0],
            "y_init": positions[:, 1],
            "flux_init": [star["flux"].value for star in stars],
            "group_id": np.ones(len(stars), dtype=int),
        }
    )
    fit_shape = tuple(size if size % 2 else size - 1 for size in image.shape)
    photometry = PSFPhotometry(
        psf_model=ImagePSF(psf_data),
        fit_shape=fit_shape,
        finder=None,
        grouper=None,
        xy_bounds=2.0,
        fitter_maxiters=500,
    )
    fit_data = image - sky
    fit_results = photometry(fit_data, error=error, init_params=init_params)
    return photometry, fit_data, fit_results


def evaluate_fitted_group(psf_data, fit_results, image_shape):
    yy, xx = np.indices(image_shape, dtype=float)
    model = np.zeros(image_shape, dtype=float)
    for row in fit_results:
        source = ImagePSF(
            psf_data,
            flux=row["flux_fit"],
            x_0=row["x_fit"],
            y_0=row["y_fit"],
        )
        model += source(xx, yy)
    return model
