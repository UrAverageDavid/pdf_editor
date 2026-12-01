#ifndef RUNNER_INK_FILTER_H_
#define RUNNER_INK_FILTER_H_

#include "ink_prediction.h"

namespace ink {
// Same screen-space filter as Dart. Kept portable for real high-rate/timing tests.
class Filter {
 public:
  void Reset(int stabilization = 0) {
    stabilization_ = std::clamp(stabilization, 0, 2);
    raw_.reset();
    vx_ = vy_ = fast_vx_ = fast_vy_ = 0;
  }
  Point Add(Point point, double dpr) {
    const auto raw = point;
    if (raw_) {
      const double elapsed = point.time - raw_->time;
      const double dt = elapsed > 0 ? std::clamp(elapsed, .000001, .05) : 1.0 / 240;
      if (elapsed <= 0 || elapsed > .05) vx_ = vy_ = fast_vx_ = fast_vy_ = 0;
      const double vx = (point.x - raw_->x) / dpr / dt;
      const double vy = (point.y - raw_->y) / dpr / dt;
      vx_ += (vx - vx_) * Alpha(1, dt); vy_ += (vy - vy_) * Alpha(1, dt);
      const double fast_alpha = Alpha(10, dt);
      fast_vx_ += (vx - fast_vx_) * fast_alpha;
      fast_vy_ += (vy - fast_vy_) * fast_alpha;
      const double speed = std::max(std::hypot(vx_, vy_),
        std::hypot(fast_vx_, fast_vy_) - 2 * fast_alpha / dt);
      const double strength = stabilization_ == 0 ? 1 : stabilization_ == 1 ? 1.6 : 2.4;
      const double alpha = Alpha((1.5 + .04 * speed) / strength, dt);
      point.x = filtered_.x + static_cast<float>((point.x - filtered_.x) * alpha);
      point.y = filtered_.y + static_cast<float>((point.y - filtered_.y) * alpha);
      const double distance = std::hypot(point.x - raw.x, point.y - raw.y);
      const double max_error = dpr * (stabilization_ == 0 ? 1 : stabilization_ == 1 ? 1.5 : 2);
      if (distance > max_error) {
        point.x = raw.x + static_cast<float>((point.x - raw.x) * max_error / distance);
        point.y = raw.y + static_cast<float>((point.y - raw.y) * max_error / distance);
      }
      point.pressure = filtered_.pressure + static_cast<float>(
        (point.pressure - filtered_.pressure) * Alpha(8, dt));
    }
    raw_ = raw;
    filtered_ = point;
    return point;
  }
 private:
  static double Alpha(double cutoff, double dt) {
    return 1 / (1 + 1 / (2 * 3.141592653589793 * cutoff * dt));
  }
  int stabilization_ = 0;
  std::optional<Point> raw_;
  Point filtered_{};
  double vx_ = 0, vy_ = 0, fast_vx_ = 0, fast_vy_ = 0;
};
}  // namespace ink
#endif
