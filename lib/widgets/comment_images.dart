import 'package:material_ui/material_ui.dart';

import '../services/chapter_text_formatter.dart';
import '../services/comment_image_saver.dart';
import 'reader/reader_illustration.dart';

class CommentImages extends StatelessWidget {
  const CommentImages({
    super.key,
    required this.imageUrls,
    this.imageSaver,
    this.docked = false,
  });

  final List<String> imageUrls;
  final bool docked;

  /// Optional test seam for saving images without network or platform channels.
  final CommentImageSaver? imageSaver;

  /// 移动端评论配图最大 144×180 逻辑像素，桌面侧栏稍大，沿用相同的解码上限。
  /// 之前和章节插图共用 2048×4096 的解码上限，单张位图最多约 33 MiB，
  /// 九宫格配图在 8 GiB 机型上会明显放大内存压力（#266）。
  static const maxDecodeWidth = 480;
  static const maxDecodeHeight = 600;

  Widget _image(String url, {BoxFit? fit}) => ReaderIllustration(
    image: ChapterImage(url: url, alt: '评论配图'),
    maxDecodeWidth: maxDecodeWidth,
    maxDecodeHeight: maxDecodeHeight,
    thumbnailFit: fit,
    allowSave: true,
    viewerTitle: '评论配图',
    imageSaver: imageSaver,
  );

  @override
  Widget build(BuildContext context) {
    if (docked && imageUrls.length == 1) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 284, maxHeight: 292),
          child: _image(imageUrls.single, fit: BoxFit.contain),
        ),
      );
    }
    if (docked && imageUrls.isNotEmpty) {
      return LayoutBuilder(
        builder: (context, constraints) {
          const gap = 6.0;
          final columns = imageUrls.length == 2 || imageUrls.length == 4
              ? 2
              : 3;
          final edge = ((constraints.maxWidth - (columns - 1) * gap) / columns)
              .clamp(1.0, 100.0)
              .floorToDouble();
          return SizedBox(
            width: columns * edge + (columns - 1) * gap,
            child: Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final url in imageUrls)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox.square(
                      dimension: edge,
                      child: _image(url, fit: BoxFit.cover),
                    ),
                  ),
              ],
            ),
          );
        },
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final url in imageUrls)
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: imageUrls.length == 1 ? 144 : 96,
              height: imageUrls.length == 1 ? 180 : 96,
              child: _image(url),
            ),
          ),
      ],
    );
  }
}
