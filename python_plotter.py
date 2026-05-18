#!/usr/bin/env python3

import sys
from pathlib import Path

import pandas as pd
import matplotlib.pyplot as plt


def load_csv(path: Path) -> pd.DataFrame:
    df = pd.read_csv(path)

    required = {
        "method",
        "round",
        "iterations",
        "fd_count",
        "total_wall_us",
        "avg_wall_us",
        "parent_user_us",
        "parent_sys_us",
        "children_user_us",
        "children_sys_us",
        "total_cpu_us",
        "avg_cpu_us",
    }

    missing = required - set(df.columns)
    if missing:
        raise ValueError(f"CSV is missing columns: {sorted(missing)}")

    # Drop incomplete/failed rows if any appeared in copied QEMU output.
    df = df.dropna(subset=["method", "fd_count", "avg_wall_us", "avg_cpu_us"])

    numeric_cols = [
        "round",
        "iterations",
        "fd_count",
        "total_wall_us",
        "avg_wall_us",
        "parent_user_us",
        "parent_sys_us",
        "children_user_us",
        "children_sys_us",
        "total_cpu_us",
        "avg_cpu_us",
    ]

    for col in numeric_cols:
        df[col] = pd.to_numeric(df[col], errors="coerce")

    df = df.dropna(subset=numeric_cols)
    df["fd_count"] = df["fd_count"].astype(int)

    return df


def aggregate(df: pd.DataFrame) -> pd.DataFrame:
    metrics = [
        "avg_wall_us",
        "avg_cpu_us",
        "parent_user_us",
        "parent_sys_us",
        "children_user_us",
        "children_sys_us",
    ]

    agg = (
        df.groupby(["method", "fd_count"], as_index=False)
        .agg(
            **{
                f"{m}_mean": (m, "mean")
                for m in metrics
            },
            **{
                f"{m}_std": (m, "std")
                for m in metrics
            },
            rounds=("round", "count"),
        )
    )

    # If only one round exists, std is NaN. For plotting, use zero error.
    for col in agg.columns:
        if col.endswith("_std"):
            agg[col] = agg[col].fillna(0)

    return agg


def plot_metric(
    agg: pd.DataFrame,
    metric: str,
    ylabel: str,
    title: str,
    out_prefix: Path,
    error_bars: bool = True,
):
    plt.figure(figsize=(9, 5.5))

    for method in sorted(agg["method"].unique()):
        g = agg[agg["method"] == method].sort_values("fd_count")

        x = g["fd_count"]
        y = g[f"{metric}_mean"]
        yerr = g[f"{metric}_std"]

        if error_bars:
            plt.errorbar(
                x,
                y,
                yerr=yerr,
                marker="o",
                capsize=3,
                linewidth=2,
                label=method,
            )
        else:
            plt.plot(
                x,
                y,
                marker="o",
                linewidth=2,
                label=method,
            )

    plt.xlabel("Number of additional file descriptors")
    plt.ylabel(ylabel)
    plt.title(title)
    plt.grid(True, alpha=0.35)
    plt.legend()
    plt.tight_layout()

    svg_path = out_prefix.with_suffix(".svg")
    png_path = out_prefix.with_suffix(".png")

    plt.savefig(svg_path)
    plt.savefig(png_path, dpi=220)
    plt.close()

    print(f"[+] saved {svg_path}")
    print(f"[+] saved {png_path}")


def plot_speedup(agg: pd.DataFrame, out_prefix: Path):
    pivot = agg.pivot(
        index="fd_count",
        columns="method",
        values="avg_wall_us_mean",
    ).sort_index()

    if "sys_spawn" not in pivot.columns or "posix_spawn" not in pivot.columns:
        print("[!] cannot plot speedup: need both sys_spawn and posix_spawn")
        return

    speedup = pivot["posix_spawn"] / pivot["sys_spawn"]

    plt.figure(figsize=(9, 5.5))
    plt.plot(
        speedup.index,
        speedup.values,
        marker="o",
        linewidth=2,
    )

    plt.axhline(1.0, linestyle="--", linewidth=1)
    plt.xlabel("Number of additional file descriptors")
    plt.ylabel("Speedup: posix_spawn avg wall / sys_spawn avg wall")
    plt.title("sys_spawn speedup over posix_spawn")
    plt.grid(True, alpha=0.35)
    plt.tight_layout()

    svg_path = out_prefix.with_suffix(".svg")
    png_path = out_prefix.with_suffix(".png")

    plt.savefig(svg_path)
    plt.savefig(png_path, dpi=220)
    plt.close()

    print(f"[+] saved {svg_path}")
    print(f"[+] saved {png_path}")


def print_summary(agg: pd.DataFrame):
    pivot = agg.pivot(
        index="fd_count",
        columns="method",
        values="avg_wall_us_mean",
    ).sort_index()

    if "sys_spawn" in pivot.columns and "posix_spawn" in pivot.columns:
        pivot["speedup_posix_over_sys"] = pivot["posix_spawn"] / pivot["sys_spawn"]

    print("\nSummary, avg wall time in us:")
    print(pivot.round(3).to_string())


def main():
    if len(sys.argv) < 2:
        print(f"usage: {sys.argv[0]} bench.csv [output_dir]")
        sys.exit(1)

    csv_path = Path(sys.argv[1])
    out_dir = Path(sys.argv[2]) if len(sys.argv) >= 3 else Path("plots")
    out_dir.mkdir(parents=True, exist_ok=True)

    df = load_csv(csv_path)
    agg = aggregate(df)

    print_summary(agg)

    plot_metric(
        agg,
        metric="avg_wall_us",
        ylabel="Average wall time per process, us",
        title="Process creation time: sys_spawn vs posix_spawn",
        out_prefix=out_dir / "avg_wall_time",
    )

    plot_metric(
        agg,
        metric="avg_cpu_us",
        ylabel="Average CPU time per process, us",
        title="CPU time: sys_spawn vs posix_spawn",
        out_prefix=out_dir / "avg_cpu_time",
    )

    plot_metric(
        agg,
        metric="children_sys_us",
        ylabel="Children kernel time, us",
        title="Kernel time in children",
        out_prefix=out_dir / "children_kernel_time",
    )

    plot_speedup(
        agg,
        out_prefix=out_dir / "sys_spawn_speedup",
    )


if __name__ == "__main__":
    main()
